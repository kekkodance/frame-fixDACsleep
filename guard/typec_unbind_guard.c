#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/*
 * frame-fixDACsleep: userspace workaround for SteamOS 0.5.12 (Linux 7.2.0)
 * qcom_pmic_typec_remove() -> tcpm_unregister_port() -> qcom_pmic_typec_set_vbus()
 * -> tcpm_vbus_change() NULL pointer Oops when dsp_service unbinds
 * c400000.spmi:pmic@7:typec@2b00 during suspend while sourcing 5V VBUS on battery.
 *
 * Loaded exclusively into dsp_service via systemd Environment="LD_PRELOAD=...".
 */

static const char *PORT_POWER_ROLE = "/sys/class/typec/port0/power_role";
static const char *PORT_TYPE_PATH  = "/sys/class/typec/port0/port_type";
static const char *PORT_PREF_ROLE  = "/sys/class/typec/port0/preferred_role";
static const char *PORT_PARTNER    = "/sys/class/typec/port0/port0-partner";

static atomic_int g_was_sourcing = 0;

static int read_small_file(const char *path, char *buf, size_t len) {
    int fd = open(path, O_RDONLY);
    if (fd < 0)
        return -1;
    ssize_t n = read(fd, buf, len - 1);
    close(fd);
    if (n < 0)
        return -1;
    buf[n] = '\0';
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r'))
        buf[--n] = '\0';
    return 0;
}

static int write_small_file(const char *path, const char *val) {
    int fd = open(path, O_WRONLY);
    if (fd < 0)
        return -1;
    ssize_t n = write(fd, val, strlen(val));
    int saved = errno;
    close(fd);
    errno = saved;
    return (n == (ssize_t)strlen(val)) ? 0 : -1;
}

static void drop_vbus_source_before_unbind(void) {
    char role[64] = {0};
    if (read_small_file(PORT_POWER_ROLE, role, sizeof(role)) != 0) {
        atomic_store(&g_was_sourcing, 0);
        return;
    }

    if (!strstr(role, "[source]")) {
        atomic_store(&g_was_sourcing, 0);
        fprintf(stderr, "[frame-fixDACsleep] port0 power_role='%s' (not sourcing VBUS), proceeding\n", role);
        fflush(stderr);
        return;
    }

    atomic_store(&g_was_sourcing, 1);
    fprintf(stderr, "[frame-fixDACsleep] port0 power_role='%s'; switching port_type to sink before unbind\n", role);
    fflush(stderr);

    if (write_small_file(PORT_TYPE_PATH, "sink\n") != 0) {
        fprintf(stderr, "[frame-fixDACsleep] WARNING: write sink failed (errno=%d: %s)\n",
                errno, strerror(errno));
        fflush(stderr);
        return;
    }

    /* Wait for partner disconnect (tcpm PORT_RESET drops VBUS in ~3ms and removes port0-partner) */
    int elapsed_ms = 0;
    const int step_ms = 20;
    const int max_ms = 500;
    while (elapsed_ms < max_ms) {
        if (access(PORT_PARTNER, F_OK) != 0)
            break;
        usleep(step_ms * 1000);
        elapsed_ms += step_ms;
    }

    /* Settle >=150ms so tcpm's 100ms PORT_RESET_WAIT_OFF -> SNK_UNATTACHED finishes */
    usleep(150 * 1000);
    elapsed_ms += 150;

    fprintf(stderr, "[frame-fixDACsleep] post-sink wait=%dms partner_present=%d; executing unbind\n",
            elapsed_ms, access(PORT_PARTNER, F_OK) == 0 ? 1 : 0);
    fflush(stderr);
}

static void *post_resume_redetect_thread(void *arg) {
    (void)arg;
    /* Let stock qcom,pmic-typec DRP detection try first */
    usleep(1600 * 1000);

    if (access(PORT_PARTNER, F_OK) == 0) {
        fprintf(stderr, "[frame-fixDACsleep] post-resume partner already attached, no nudge needed\n");
        fflush(stderr);
        return NULL;
    }

    /* Nudge out of Try.SNK TOGGLING stall on passive USB-C splitters/DACs */
    fprintf(stderr, "[frame-fixDACsleep] post-resume partner missing after 1.6s; nudging DRP (preferred_role=none, sink->dual)\n");
    fflush(stderr);

    (void)write_small_file(PORT_PREF_ROLE, "none\n");
    if (write_small_file(PORT_TYPE_PATH, "sink\n") == 0) {
        usleep(200 * 1000);
        (void)write_small_file(PORT_TYPE_PATH, "dual\n");
    }

    usleep(1500 * 1000);
    fprintf(stderr, "[frame-fixDACsleep] post-nudge partner_present=%d\n",
            access(PORT_PARTNER, F_OK) == 0 ? 1 : 0);
    fflush(stderr);
    return NULL;
}

static void schedule_post_resume_check(void) {
    char ptype[64] = {0};
    if (read_small_file(PORT_TYPE_PATH, ptype, sizeof(ptype)) == 0 && !strstr(ptype, "[dual]")) {
        (void)write_small_file(PORT_TYPE_PATH, "dual\n");
    }

    if (atomic_exchange(&g_was_sourcing, 0) == 1) {
        pthread_t tid;
        if (pthread_create(&tid, NULL, post_resume_redetect_thread, NULL) == 0) {
            pthread_detach(tid);
        }
    }
}

int system(const char *command) {
    int (*real_system)(const char *) = (int (*)(const char *))dlsym(RTLD_NEXT, "system");
    if (!real_system)
        return -1;

    if (!command)
        return real_system(command);

    if (strstr(command, "qcom,pmic-typec/unbind") != NULL) {
        drop_vbus_source_before_unbind();
        return real_system(command);
    }

    if (strstr(command, "qcom,pmic-typec/bind") != NULL) {
        int rc = real_system(command);
        if (rc == 0)
            schedule_post_resume_check();
        return rc;
    }

    return real_system(command);
}
