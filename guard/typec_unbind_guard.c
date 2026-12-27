#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

/* Steam Frame's Qualcomm PMIC port and its OTG source regulator. */
#define TYPEC_DEVICE "c400000.spmi:pmic@7:typec@2b00"
#define DRIVER "/sys/bus/platform/drivers/qcom,pmic-typec"
#define VBUS_REGULATORS \
    "/sys/bus/platform/devices/c400000.spmi:pmic@7:usb-vbus-regulator@2700/regulator"

enum port_type { TYPE_UNKNOWN, TYPE_DUAL, TYPE_SOURCE, TYPE_SINK };

struct port {
    int fd;
    char partner[sizeof(((struct dirent *)0)->d_name) + sizeof("-partner")];
};

struct unbound_port {
    enum port_type previous_type;
    bool changed_type;
    bool was_sourcing;
};

static pthread_mutex_t transition_lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_uint generation;
static struct unbound_port pending_resume;

static void report(const char *message) {
    fprintf(stderr, "[frame-fixDACsleep] %s\n", message);
}

static int numbered_child(const char *path, const char *prefix, char *name) {
    DIR *dir = opendir(path);
    if (!dir)
        return -1;

    int fd = -1;
    size_t prefix_len = strlen(prefix);
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        const char *number = entry->d_name;
        if (strncmp(number, prefix, prefix_len) != 0)
            continue;
        number += prefix_len;
        if (!*number || number[strspn(number, "0123456789")] != '\0')
            continue;
        if (fd >= 0) {
            close(fd);
            fd = -1;
            break;
        }
        fd = openat(dirfd(dir), entry->d_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (fd < 0)
            break;
        if (name)
            strcpy(name, entry->d_name);
    }
    closedir(dir);
    return fd;
}

static struct port open_port(void) {
    struct port port = { .fd = -1 };
    char name[sizeof(((struct dirent *)0)->d_name)];
    port.fd = numbered_child(DRIVER "/" TYPEC_DEVICE "/typec", "port", name);
    if (port.fd >= 0)
        snprintf(port.partner, sizeof(port.partner), "%s-partner", name);
    return port;
}

static bool read_value(int dir, const char *name, char *value, size_t size) {
    int fd = openat(dir, name, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return false;
    ssize_t count = TEMP_FAILURE_RETRY(read(fd, value, size - 1));
    close(fd);
    if (count <= 0 || (size_t)count == size - 1)
        return false;
    while (count > 0 && value[count - 1] == '\n')
        --count;
    value[count] = '\0';
    return count > 0;
}

static bool write_value(int dir, const char *name, const char *value) {
    int fd = openat(dir, name, O_WRONLY | O_CLOEXEC);
    if (fd < 0)
        return false;
    size_t size = strlen(value);
    ssize_t count = TEMP_FAILURE_RETRY(write(fd, value, size));
    close(fd);
    return count == (ssize_t)size;
}

static enum port_type read_port_type(int fd) {
    char value[64];
    if (read_value(fd, "port_type", value, sizeof(value))) {
        if (strstr(value, "[dual]"))
            return TYPE_DUAL;
        if (strstr(value, "[source]"))
            return TYPE_SOURCE;
        if (strstr(value, "[sink]"))
            return TYPE_SINK;
    }
    return TYPE_UNKNOWN;
}

static bool set_port_type(int fd, enum port_type type) {
    static const char *const values[] = { NULL, "dual", "source", "sink" };
    return type != TYPE_UNKNOWN && write_value(fd, "port_type", values[type]);
}

static int open_source_regulator(void) {
    int fd = numbered_child(VBUS_REGULATORS, "regulator.", NULL);
    char name[32];
    struct stat consumer, controller;
    /* Verify that this regulator really supplies the port we are about to unbind. */
    if (fd >= 0 &&
        (!read_value(fd, "name", name, sizeof(name)) || strcmp(name, "usb_vbus") != 0 ||
         fstatat(fd, TYPEC_DEVICE "-vdd-vbus", &consumer, 0) != 0 ||
         stat(DRIVER "/" TYPEC_DEVICE, &controller) != 0 ||
         consumer.st_dev != controller.st_dev || consumer.st_ino != controller.st_ino)) {
        close(fd);
        return -1;
    }
    return fd;
}

/* The Qualcomm regulator's state reads the PMIC OTG enable bit, not partner presence. */
static int source_enabled(int fd) {
    char state[32];
    if (read_value(fd, "state", state, sizeof(state))) {
        if (strcmp(state, "disabled") == 0)
            return 0;
        if (strcmp(state, "enabled") == 0)
            return 1;
    }
    return -1;
}

static int partner_present(const struct port *port) {
    struct stat status;
    if (fstatat(port->fd, port->partner, &status, AT_SYMLINK_NOFOLLOW) == 0)
        return 1;
    return errno == ENOENT ? 0 : -1;
}

static void wait_ms(unsigned int milliseconds) {
    struct timespec remaining = {
        .tv_sec = milliseconds / 1000,
        .tv_nsec = (milliseconds % 1000) * 1000000L,
    };
    while (nanosleep(&remaining, &remaining) < 0 && errno == EINTR) {
    }
}

static bool prepare_unbind(const struct port *port, int regulator, struct unbound_port *state) {
    state->previous_type = read_port_type(port->fd);
    int sourcing = source_enabled(regulator);
    if (state->previous_type == TYPE_UNKNOWN || sourcing < 0)
        return false;

    /* Pin the port to sink before checking again so it cannot start sourcing mid-unbind. */
    state->was_sourcing = sourcing == 1;
    state->changed_type = state->previous_type != TYPE_SINK;
    if (state->changed_type && !set_port_type(port->fd, TYPE_SINK))
        return false;

    int off_since = -1;
    for (int elapsed = 0; elapsed <= 660; elapsed += 20) {
        sourcing = source_enabled(regulator);
        if (sourcing < 0 || read_port_type(port->fd) != TYPE_SINK)
            return false;
        if (sourcing) {
            off_since = -1;
        } else if (off_since < 0) {
            off_since = elapsed;
        } else if (elapsed - off_since >= 160) {
            return true;
        }
        if (elapsed < 660)
            wait_ms(20);
    }
    return false;
}

static void restore_sink_override(int fd, const struct unbound_port *state) {
    if (state->changed_type && read_port_type(fd) == TYPE_SINK &&
        !set_port_type(fd, state->previous_type))
        report("could not restore the prior port type after a failed unbind");
}

static void nudge_unattached_port(const struct port *port, unsigned int wake_generation) {
    char preferred[32];
    if (read_port_type(port->fd) != TYPE_DUAL || partner_present(port) != 0 ||
        !read_value(port->fd, "preferred_role", preferred, sizeof(preferred)) ||
        (strcmp(preferred, "sink") && strcmp(preferred, "source") && strcmp(preferred, "none")))
        return;

    if (!write_value(port->fd, "preferred_role", "none")) {
        report("could not clear the preferred role for resume redetection");
        return;
    }
    if (set_port_type(port->fd, TYPE_SINK)) {
        for (int elapsed = 0; elapsed < 200 && atomic_load(&generation) == wake_generation; elapsed += 20)
            wait_ms(20);
        if (read_port_type(port->fd) == TYPE_SINK && !set_port_type(port->fd, TYPE_DUAL))
            report("could not restore dual port type after the resume nudge");
    } else {
        report("could not switch to sink for the resume nudge");
    }

    int attached = partner_present(port);
    for (int elapsed = 0; elapsed < 1500 && attached == 0 &&
         atomic_load(&generation) == wake_generation; elapsed += 20) {
        wait_ms(20);
        attached = partner_present(port);
    }
    char current[32];
    if (read_value(port->fd, "preferred_role", current, sizeof(current)) &&
        strcmp(current, "none") == 0 && !write_value(port->fd, "preferred_role", preferred))
        report("could not restore the prior preferred role");
    if (attached == 1)
        report("USB-C partner attached after the resume nudge");
    else if (atomic_load(&generation) == wake_generation)
        report("resume nudge did not confirm a USB-C partner");
}

static void *post_resume_check(void *arg) {
    unsigned int wake_generation = *(unsigned int *)arg;
    free(arg);
    wait_ms(1600);
    pthread_mutex_lock(&transition_lock);
    if (atomic_load(&generation) == wake_generation) {
        struct port port = open_port();
        if (port.fd >= 0) {
            nudge_unattached_port(&port, wake_generation);
            close(port.fd);
        }
    }
    pthread_mutex_unlock(&transition_lock);
    return NULL;
}

static void finish_resume(unsigned int wake_generation) {
    struct unbound_port state = pending_resume;
    pending_resume = (struct unbound_port){ 0 };
    if (state.previous_type == TYPE_UNKNOWN)
        return;

    if (state.changed_type) {
        struct port port = open_port();
        if (port.fd < 0) {
            report("could not find the rebound Type-C port");
            return;
        }
        enum port_type type = read_port_type(port.fd);
        if (type == TYPE_DUAL && type != state.previous_type &&
            !set_port_type(port.fd, state.previous_type))
            report("could not restore the prior Type-C port type on resume");
        close(port.fd);
    }
    if (!state.was_sourcing || state.previous_type != TYPE_DUAL)
        return;

    unsigned int *job = malloc(sizeof(*job));
    if (job) {
        *job = wake_generation;
        pthread_t thread;
        if (pthread_create(&thread, NULL, post_resume_check, job) == 0) {
            pthread_detach(thread);
            return;
        }
        free(job);
    }
    report("could not schedule resume redetection");
}

static bool matches_command(const char *command, const char *operation) {
    char expected[sizeof("echo \"" TYPEC_DEVICE "\" > " DRIVER "/unbind")];
    const char *quotes[] = { "\"", "'", "" };
    for (size_t i = 0; i < sizeof(quotes) / sizeof(quotes[0]); ++i) {
        snprintf(expected, sizeof(expected), "echo %s%s%s > " DRIVER "/%s",
                 quotes[i], TYPEC_DEVICE, quotes[i], operation);
        if (strcmp(command, expected) == 0)
            return true;
    }
    return false;
}

int system(const char *command) {
    int (*real_system)(const char *) = (int (*)(const char *))dlsym(RTLD_NEXT, "system");
    if (!real_system) {
        errno = ENOSYS;
        return -1;
    }
    if (!command || strcmp(program_invocation_short_name, "dsp_service") != 0)
        return real_system(command);

    bool unbind = matches_command(command, "unbind");
    bool bind = matches_command(command, "bind");
    if (!unbind && !bind) {
        if (strstr(command, DRIVER "/unbind") && strstr(command, TYPEC_DEVICE)) {
            report("refusing an unrecognized Type-C unbind command");
            errno = EINVAL;
            return -1;
        }
        return real_system(command);
    }

    unsigned int operation = atomic_fetch_add(&generation, 1) + 1;
    pthread_mutex_lock(&transition_lock);
    int result = -1;
    int saved_errno = EBUSY;
    if (unbind) {
        struct port port = open_port();
        int regulator = open_source_regulator();
        struct unbound_port state = { 0 };
        if (port.fd >= 0 && regulator >= 0 && prepare_unbind(&port, regulator, &state)) {
            report("source regulator is disabled and the port is sink-only; allowing unbind");
            result = real_system(command);
            saved_errno = errno;
            if (result == 0)
                pending_resume = state;
        } else {
            report("refusing Type-C unbind: could not confirm sink-only mode and source regulator off");
        }
        if (result != 0 && port.fd >= 0)
            restore_sink_override(port.fd, &state);
        if (regulator >= 0)
            close(regulator);
        if (port.fd >= 0)
            close(port.fd);
    } else {
        result = real_system(command);
        saved_errno = errno;
        if (result == 0)
            finish_resume(operation);
    }
    pthread_mutex_unlock(&transition_lock);
    errno = saved_errno;
    return result;
}
