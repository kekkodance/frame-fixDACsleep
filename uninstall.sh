#!/bin/sh
# Completely remove frame-fixDACsleep (guard + ultrasonic keep-alive) from Steam Frame.
#
# Works both offline and piped via curl:
#   curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/uninstall.sh | sh
#   sudo /var/lib/frame-fixdacsleep/uninstall.sh
set -eu

REPO_RAW="${FRAME_FIXDACSLEEP_RAW_URL:-https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main}"

if [ "$#" -gt 0 ]; then
    case "$1" in
        -h|--help) echo "Usage: sh uninstall.sh"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
fi

TMP_U=""
BACKUP=""
ROLLBACK=0
cleanup_tmp() {
    if [ "$ROLLBACK" -eq 1 ]; then
        recovered=1
        if [ -e "$BACKUP/guard" ] || [ -L "$BACKUP/guard" ]; then
            cp -a -- "$BACKUP/guard" "$DROPIN" || recovered=0
        fi
        if [ -e "$BACKUP/legacy" ] || [ -L "$BACKUP/legacy" ]; then
            cp -a -- "$BACKUP/legacy" "$LEGACY_DROPIN" || recovered=0
        fi
        if [ "$recovered" -ne 1 ] || ! systemctl daemon-reload || ! systemctl restart dsp_service.service; then
            echo "ERROR: Recovery failed. Drop-in backups retained in $BACKUP." >&2
            BACKUP=""
        fi
    fi
    if [ -n "$TMP_U" ]; then rm -f -- "$TMP_U" || true; fi
    if [ -n "$BACKUP" ]; then rm -rf -- "$BACKUP" || true; fi
    return 0
}
trap cleanup_tmp EXIT
trap 'exit 1' HUP INT TERM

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
    sudo env "FRAME_FIXDACSLEEP_USER=$TARGET_USER" sh "$TARGET"
    exit 0
fi

LIB=/var/lib/frame-fixdacsleep
DROPIN_DIR=/etc/systemd/system/dsp_service.service.d
DROPIN="$DROPIN_DIR/10-frame-fixdacsleep.conf"
LEGACY_DROPIN="$DROPIN_DIR/10-typec-vbus-guard.conf"
exec 9>/run/lock/frame-fixdacsleep.lock
flock -w 15 9 || { echo "ERROR: Another frame-fixDACsleep operation is in progress." >&2; exit 1; }

if [ -s "$LIB/keepalive-user" ]; then TARGET_USER=$(cat "$LIB/keepalive-user"); fi

echo "=== Uninstalling frame-fixDACsleep ==="
if [ -e "$DROPIN" ] || [ -L "$DROPIN" ] || [ -e "$LEGACY_DROPIN" ] || [ -L "$LEGACY_DROPIN" ]; then
    BACKUP=$(mktemp -d /var/lib/.frame-fixdacsleep-remove.XXXXXX)
    if [ -e "$DROPIN" ] || [ -L "$DROPIN" ]; then cp -a -- "$DROPIN" "$BACKUP/guard"; fi
    if [ -e "$LEGACY_DROPIN" ] || [ -L "$LEGACY_DROPIN" ]; then cp -a -- "$LEGACY_DROPIN" "$BACKUP/legacy"; fi
    ROLLBACK=1
    rm -f -- "$DROPIN" "$LEGACY_DROPIN"
    if ! systemctl daemon-reload || ! systemctl restart dsp_service.service ||
       ! systemctl is-active --quiet dsp_service.service; then
        echo "ERROR: dsp_service failed to restart; restoring its guard drop-in." >&2
        exit 1
    fi
    ROLLBACK=0
fi

if id "$TARGET_USER" >/dev/null 2>&1; then
    USER_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    USER_UID=$(id -u "$TARGET_USER")
    if [ -n "$USER_HOME" ]; then
        as_user() { runuser -u "$TARGET_USER" -- "$@"; }
        user_systemctl() { as_user env "XDG_RUNTIME_DIR=/run/user/$USER_UID" systemctl --user "$@"; }
        UNIT="$USER_HOME/.config/systemd/user/usb-dac-keepalive.service"
        USER_MANAGER=0
        if user_systemctl show-environment >/dev/null 2>&1; then
            USER_MANAGER=1
            if as_user test -f "$UNIT" || user_systemctl is-active --quiet usb-dac-keepalive.service; then
                user_systemctl disable --now usb-dac-keepalive.service
            fi
        elif [ -S "/run/user/$USER_UID/systemd/private" ]; then
            echo "ERROR: Could not reach the keep-alive user manager for $TARGET_USER." >&2
            exit 1
        fi
        as_user rm -f -- "$UNIT" \
            "$USER_HOME/.config/systemd/user/default.target.wants/usb-dac-keepalive.service" \
            "$USER_HOME/.local/bin/usb-dac-keepalive.sh" \
            "$USER_HOME/.local/share/usb-dac-keepalive/tone_21khz_m48db.raw"
        as_user rmdir -- "$USER_HOME/.local/share/usb-dac-keepalive" 2>/dev/null || true
        if [ "$USER_MANAGER" -eq 1 ]; then user_systemctl daemon-reload; fi
    fi
fi

rmdir "$DROPIN_DIR" 2>/dev/null || true
rm -rf -- "$LIB" /var/lib/frame-typec-guard
echo "Removed frame-fixDACsleep guard, dsp_service drop-in, and usb-dac-keepalive service."
