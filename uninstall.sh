#!/bin/sh
# Completely remove frame-fixDACsleep (guard + ultrasonic keep-alive) from Steam Frame.
#
# Works both offline and piped via curl:
#   curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/uninstall.sh | sh
#   sudo /var/lib/frame-fixdacsleep/uninstall.sh
set -eu

REPO_RAW="${FRAME_FIXDACSLEEP_RAW_URL:-https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main}"

TMP_U=""
cleanup_tmp() {
    if [ -n "$TMP_U" ]; then rm -f "$TMP_U"; fi
    if [ -n "${FRAME_FIXDACSLEEP_CLEANUP_FILE:-}" ]; then rm -f "$FRAME_FIXDACSLEEP_CLEANUP_FILE"; fi
    return 0
}
trap cleanup_tmp EXIT

TARGET_USER="${FRAME_FIXDACSLEEP_USER:-${SUDO_USER:-$(id -un)}}"
if [ "$TARGET_USER" = "root" ] && id steamos >/dev/null 2>&1; then
    TARGET_USER="steamos"
fi

if [ "$(id -u)" -ne 0 ]; then
    if [ -n "${0:-}" ] && [ -f "$0" ]; then
        TARGET="$0"
    else
        TMP_U=$(mktemp)
        curl -fsSL "${REPO_RAW}/uninstall.sh" -o "$TMP_U"
        TARGET="$TMP_U"
    fi
    if [ -r /dev/tty ]; then
        exec sudo env "FRAME_FIXDACSLEEP_CLEANUP_FILE=$TMP_U" "FRAME_FIXDACSLEEP_USER=$TARGET_USER" sh "$TARGET" </dev/tty
    else
        exec sudo env "FRAME_FIXDACSLEEP_CLEANUP_FILE=$TMP_U" "FRAME_FIXDACSLEEP_USER=$TARGET_USER" sh "$TARGET"
    fi
fi

echo "=== Uninstalling frame-fixDACsleep ==="
rm -f /etc/systemd/system/dsp_service.service.d/10-frame-fixdacsleep.conf \
      /etc/systemd/system/dsp_service.service.d/10-typec-vbus-guard.conf
rmdir /etc/systemd/system/dsp_service.service.d 2>/dev/null || true

rm -rf /var/lib/frame-fixdacsleep /var/lib/frame-typec-guard

systemctl daemon-reload
systemctl restart dsp_service.service || true

if id "$TARGET_USER" >/dev/null 2>&1; then
    USER_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    USER_UID=$(id -u "$TARGET_USER")
    if [ -n "$USER_HOME" ] && [ -d "$USER_HOME" ]; then
        if [ -d "/run/user/${USER_UID}" ]; then
            su - "$TARGET_USER" -c "XDG_RUNTIME_DIR=/run/user/${USER_UID} systemctl --user disable --now usb-dac-keepalive.service" >/dev/null 2>&1 || true
            su - "$TARGET_USER" -c "XDG_RUNTIME_DIR=/run/user/${USER_UID} systemctl --user daemon-reload" >/dev/null 2>&1 || true
        fi
        rm -f "$USER_HOME/.config/systemd/user/usb-dac-keepalive.service" \
              "$USER_HOME/.config/systemd/user/default.target.wants/usb-dac-keepalive.service" \
              "$USER_HOME/.local/bin/usb-dac-keepalive.sh"
        rm -rf "$USER_HOME/.local/share/usb-dac-keepalive"
    fi
fi

echo "Removed frame-fixDACsleep guard, dsp_service drop-in, and usb-dac-keepalive service."
