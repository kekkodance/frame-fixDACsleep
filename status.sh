#!/bin/bash
# One-shot status check for frame-fixDACsleep on Valve Steam Frame.
set -u

echo "DATE: $(date '+%Y-%m-%d %H:%M:%S')"
echo "KERNEL: $(uname -r)"

echo "--- DSP_SERVICE GUARD ---"
echo "dsp_service active=$(systemctl is-active dsp_service.service 2>&1 || true)"
DSP_PID=$(systemctl show -p MainPID --value dsp_service.service 2>/dev/null) || DSP_PID=0
if [ "${DSP_PID:-0}" -eq 0 ]; then
    echo "(dsp_service has no MainPID)"
elif [ -r "/proc/${DSP_PID}/maps" ]; then
    echo "dsp_service PID=$DSP_PID"
    awk '/libtypec_unbind_guard/ { if (++found <= 2) print } END { if (!found) print "(guard NOT mapped)" }' \
        "/proc/${DSP_PID}/maps" || echo "(could not read guard mapping)"
else
    echo "(cannot inspect /proc/${DSP_PID}/maps; run with sudo)"
fi

echo "--- TYPE-C PORT0 STATE ---"
for f in power_role port_type preferred_role data_role; do
    [ -r "/sys/class/typec/port0/$f" ] && echo "  $f: $(cat "/sys/class/typec/port0/$f")"
done
[ -e /sys/class/typec/port0/port0-partner ] && echo "  partner: present" || echo "  partner: none"

echo "--- RECENT GUARD LOGS ---"
journalctl -u dsp_service -b --no-pager 2>/dev/null | grep -E "frame-fixDACsleep|typec-unbind-guard|USB charger (un)?bind" | tail -n 12 || true

echo "--- USB AUDIO & KEEPALIVE ---"
lsusb 2>/dev/null || true
TARGET_USER="${FRAME_FIXDACSLEEP_USER:-${SUDO_USER:-$(id -un)}}"
if [ -s /var/lib/frame-fixdacsleep/keepalive-user ] && [ -z "${FRAME_FIXDACSLEEP_USER:-}" ]; then
    TARGET_USER=$(cat /var/lib/frame-fixdacsleep/keepalive-user)
fi
if [ "$TARGET_USER" = "root" ] && id steamos >/dev/null 2>&1; then
    TARGET_USER="steamos"
fi
USER_UID=$(id -u "$TARGET_USER" 2>/dev/null) || USER_UID=""
if [ -n "$USER_UID" ] && [ -d "/run/user/${USER_UID}" ]; then
    if [ "$(id -u)" -eq "$USER_UID" ]; then
        XDG_RUNTIME_DIR="/run/user/${USER_UID}" systemctl --user is-active usb-dac-keepalive.service 2>/dev/null | sed 's/^/usb-dac-keepalive: /' || true
        SINKS=$(XDG_RUNTIME_DIR="/run/user/${USER_UID}" pactl list sinks short 2>/dev/null)
    else
        runuser -u "$TARGET_USER" -- env "XDG_RUNTIME_DIR=/run/user/${USER_UID}" systemctl --user is-active usb-dac-keepalive.service 2>/dev/null | sed 's/^/usb-dac-keepalive: /' || true
        SINKS=$(runuser -u "$TARGET_USER" -- env "XDG_RUNTIME_DIR=/run/user/${USER_UID}" pactl list sinks short 2>/dev/null)
    fi
    if [ "$?" -ne 0 ]; then
        echo "(could not query the audio graph for $TARGET_USER)"
    else
        printf '%s\n' "$SINKS" | grep -i usb || echo "(no USB PipeWire sink)"
    fi
else
    echo "(no active user audio session for $TARGET_USER)"
fi
