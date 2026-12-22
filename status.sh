#!/bin/bash
# One-shot status check for frame-fixDACsleep on Valve Steam Frame.
set -u

echo "DATE: $(date '+%Y-%m-%d %H:%M:%S')"
echo "KERNEL: $(uname -r)"

echo "--- DSP_SERVICE GUARD ---"
echo "dsp_service active=$(systemctl is-active dsp_service.service 2>&1 || true)"
DSP_PID=$(pgrep -x dsp_service | head -n 1 || true)
echo "dsp_service PID=${DSP_PID:-none}"
if [ -n "$DSP_PID" ] && [ -r "/proc/${DSP_PID}/maps" ]; then
    grep "libtypec_unbind_guard" "/proc/${DSP_PID}/maps" | head -n 2 || echo "(guard NOT mapped)"
else
    echo "(run with sudo to inspect /proc/${DSP_PID}/maps)"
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
TARGET_USER="${SUDO_USER:-$(id -un)}"
if [ "$TARGET_USER" = "root" ] && id steamos >/dev/null 2>&1; then
    TARGET_USER="steamos"
fi
USER_UID=$(id -u "$TARGET_USER" 2>/dev/null || echo 1000)
if [ -d "/run/user/${USER_UID}" ]; then
    if [ "$(id -u)" -eq "$USER_UID" ]; then
        XDG_RUNTIME_DIR="/run/user/${USER_UID}" systemctl --user is-active usb-dac-keepalive.service 2>/dev/null | sed 's/^/usb-dac-keepalive: /' || true
        XDG_RUNTIME_DIR="/run/user/${USER_UID}" pactl list sinks short 2>/dev/null | grep -i usb || echo "(no USB PipeWire sink)"
    else
        su - "$TARGET_USER" -c "XDG_RUNTIME_DIR=/run/user/${USER_UID} systemctl --user is-active usb-dac-keepalive.service" 2>/dev/null | sed 's/^/usb-dac-keepalive: /' || true
        su - "$TARGET_USER" -c "XDG_RUNTIME_DIR=/run/user/${USER_UID} pactl list sinks short" 2>/dev/null | grep -i usb || echo "(no USB PipeWire sink)"
    fi
fi
