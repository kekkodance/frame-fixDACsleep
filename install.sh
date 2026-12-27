#!/bin/sh
# Install or update frame-fixDACsleep on Valve Steam Frame.
#
# Works both from a local clone and piped directly via curl:
#   curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/install.sh | sh -s -- --no-keepalive
#   sudo sh install.sh [--no-keepalive]
set -eu

REPO_RAW="${FRAME_FIXDACSLEEP_RAW_URL:-}"
INSTALL_KEEPALIVE=1
ARGS_SAVE=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --no-keepalive)
            INSTALL_KEEPALIVE=0
            ARGS_SAVE="$ARGS_SAVE --no-keepalive"
            ;;
        -h|--help)
            sed -n '2,8p' "$0" 2>/dev/null || echo "Usage: sh install.sh [--no-keepalive]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
    shift
done

SCRIPT_DIR=""
if [ -n "${0:-}" ] && [ -f "$0" ]; then
    SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
fi

STAGE=""
BUILD=""
ROLLBACK_GUARD=0

restore_file() {
    if [ -e "$1" ] || [ -L "$1" ]; then
        mv -fT -- "$1" "$2"
    else
        rm -f -- "$2"
    fi
}

cleanup_stage() {
    if [ "$ROLLBACK_GUARD" -eq 1 ]; then
        recovered=1
        echo "Guard activation failed; restoring the preceding dsp_service configuration." >&2
        restore_file "$BUILD/old-library" "$LIB/libtypec_unbind_guard.so" || recovered=0
        restore_file "$BUILD/old-dropin" "$DROPIN" || recovered=0
        restore_file "$BUILD/old-legacy-dropin" "$LEGACY_DROPIN" || recovered=0
        if [ "$recovered" -ne 1 ] || ! systemctl daemon-reload || ! systemctl restart dsp_service.service; then
            echo "ERROR: Automatic dsp_service recovery failed. Backups retained in $BUILD." >&2
            BUILD=""
        fi
    fi
    if [ -n "$BUILD" ]; then rm -rf -- "$BUILD" || true; fi
    if [ -n "$STAGE" ]; then rm -rf -- "$STAGE" || true; fi
    return 0
}
trap cleanup_stage EXIT
trap 'exit 1' HUP INT TERM

if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/guard/typec_unbind_guard.c" ]; then
    SRC="$SCRIPT_DIR"
else
    STAGE=$(mktemp -d)
    if [ -z "$REPO_RAW" ]; then
        echo "Downloading a single frame-fixDACsleep source snapshot..."
        curl -fsSL https://github.com/kekkodance/frame-fixDACsleep/archive/refs/heads/main.tar.gz -o "$STAGE/source.tar.gz"
        tar -xzf "$STAGE/source.tar.gz" -C "$STAGE" --strip-components=1
    else
        mkdir -p "$STAGE/guard" "$STAGE/keepalive"
        echo "Downloading frame-fixDACsleep files from ${REPO_RAW}..."
        for rel in install.sh uninstall.sh status.sh guard/typec_unbind_guard.c \
            guard/10-frame-fixdacsleep.conf keepalive/usb-dac-keepalive.sh \
            keepalive/usb-dac-keepalive.service; do
            curl -fsSL "${REPO_RAW}/${rel}" -o "${STAGE}/${rel}"
        done
    fi
    SRC="$STAGE"
fi

TARGET_USER="${FRAME_FIXDACSLEEP_USER:-${SUDO_USER:-$(id -un)}}"
if [ "$TARGET_USER" = "root" ] && id steamos >/dev/null 2>&1; then
    TARGET_USER="steamos"
fi

if [ "$(id -u)" -ne 0 ]; then
    # shellcheck disable=SC2086
    sudo env "FRAME_FIXDACSLEEP_USER=$TARGET_USER" sh "${SRC}/install.sh" $ARGS_SAVE
    exit 0
fi

LIB=/var/lib/frame-fixdacsleep
DROPIN_DIR=/etc/systemd/system/dsp_service.service.d
DROPIN="$DROPIN_DIR/10-frame-fixdacsleep.conf"
LEGACY_DROPIN="$DROPIN_DIR/10-typec-vbus-guard.conf"

for tool in gcc flock; do
    command -v "$tool" >/dev/null 2>&1 || { echo "ERROR: $tool is required." >&2; exit 1; }
done
if [ "$(systemctl show -p LoadState --value dsp_service.service)" != loaded ] ||
   [ ! -d '/sys/bus/platform/drivers/qcom,pmic-typec/c400000.spmi:pmic@7:typec@2b00/typec' ] ||
   [ ! -d '/sys/bus/platform/devices/c400000.spmi:pmic@7:usb-vbus-regulator@2700/regulator' ]; then
    echo "ERROR: The expected Steam Frame DSP service and USB-C hardware were not found." >&2
    exit 1
fi
for source in guard/typec_unbind_guard.c guard/10-frame-fixdacsleep.conf; do
    [ -s "$SRC/$source" ] || { echo "ERROR: Missing source file: $source" >&2; exit 1; }
done

exec 9>/run/lock/frame-fixdacsleep.lock
flock -w 15 9 || { echo "ERROR: Another frame-fixDACsleep operation is in progress." >&2; exit 1; }
DSP_ENV=$(systemctl show -p Environment --value dsp_service.service)
if printf '%s\n' "$DSP_ENV" | grep -q 'LD_PRELOAD=' &&
   ! printf '%s\n' "$DSP_ENV" |
       grep -Eq '(^|[[:space:]])LD_PRELOAD=(/var/lib/frame-fixdacsleep/libtypec_unbind_guard\.so|/var/lib/frame-typec-guard/[^[:space:]":]+)([[:space:]]|$)'; then
    echo "ERROR: dsp_service has a different LD_PRELOAD setting; it was left unchanged." >&2
    exit 1
fi
if [ -s "$LIB/keepalive-user" ]; then
    INSTALLED_USER=$(cat "$LIB/keepalive-user")
    if [ "$INSTALL_KEEPALIVE" -eq 1 ] && [ "$INSTALLED_USER" != "$TARGET_USER" ]; then
        echo "ERROR: The keep-alive is already installed for $INSTALLED_USER." >&2
        exit 1
    fi
    TARGET_USER="$INSTALLED_USER"
fi
if [ "$INSTALL_KEEPALIVE" -eq 1 ]; then
    for tool in runuser python3 pactl pw-cat pw-link setsid timeout; do
        command -v "$tool" >/dev/null 2>&1 || { echo "ERROR: $tool is required for keep-alive." >&2; exit 1; }
    done
    for source in keepalive/usb-dac-keepalive.sh keepalive/usb-dac-keepalive.service; do
        [ -s "$SRC/$source" ] || { echo "ERROR: Missing source file: $source" >&2; exit 1; }
    done
    USER_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    if [ -z "$USER_HOME" ] || ! runuser -u "$TARGET_USER" -- test -d "$USER_HOME"; then
        echo "ERROR: No usable home directory for keep-alive user $TARGET_USER." >&2
        exit 1
    fi
fi

echo "=== frame-fixDACsleep install ($(date '+%Y-%m-%d %H:%M:%S')) ==="
install -d -m 0755 "$LIB"
(umask 022; mkdir -p "$DROPIN_DIR")
BUILD=$(mktemp -d "$LIB/.install.XXXXXX")

echo "--- Compiling libtypec_unbind_guard.so ---"
install -m 0644 -o root -g root "$SRC/guard/typec_unbind_guard.c" "$BUILD/guard.c"
gcc -std=gnu11 -O2 -Wall -Wextra -shared -fPIC \
    -o "$BUILD/libtypec_unbind_guard.so" "$BUILD/guard.c" -ldl -pthread
chmod 0755 "$BUILD/libtypec_unbind_guard.so"

backup_file() {
    if [ -e "$1" ] || [ -L "$1" ]; then cp -a -- "$1" "$2"; fi
}
backup_file "$LIB/libtypec_unbind_guard.so" "$BUILD/old-library"
backup_file "$DROPIN" "$BUILD/old-dropin"
backup_file "$LEGACY_DROPIN" "$BUILD/old-legacy-dropin"
ROLLBACK_GUARD=1
mv -fT -- "$BUILD/libtypec_unbind_guard.so" "$LIB/libtypec_unbind_guard.so"
rm -f -- "$LEGACY_DROPIN"

echo "--- Installing dsp_service systemd drop-in ---"
install -m 0644 -o root -g root "$SRC/guard/10-frame-fixdacsleep.conf" "$DROPIN"

systemctl daemon-reload
systemctl restart dsp_service.service
GUARD_PATH="$LIB/libtypec_unbind_guard.so"
GUARD_INODE=$(stat -Lc '%i' "$GUARD_PATH")
VERIFIED=0
for attempt in 1 2 3 4 5; do
    DSP_PID=$(systemctl show -p MainPID --value dsp_service.service)
    if [ "${DSP_PID:-0}" -gt 0 ] && systemctl is-active --quiet dsp_service.service &&
       awk -v inode="$GUARD_INODE" -v path="$GUARD_PATH" \
           '$5 == inode && $6 == path { found=1 } END { exit !found }' \
           "/proc/${DSP_PID}/maps" 2>/dev/null; then
        VERIFIED=1
        break
    fi
    sleep 1
done
if [ "$VERIFIED" -ne 1 ]; then
    echo "ERROR: dsp_service did not map the new guard." >&2
    exit 1
fi
ROLLBACK_GUARD=0
echo "Verified: new guard mapped into dsp_service (PID $DSP_PID)."
install -m 0644 -o root -g root "$BUILD/guard.c" "$LIB/typec_unbind_guard.c"
[ -f "$SRC/uninstall.sh" ] && install -m 0755 -o root -g root "$SRC/uninstall.sh" "$LIB/uninstall.sh"
[ -f "$SRC/status.sh" ] && install -m 0755 -o root -g root "$SRC/status.sh" "$LIB/status.sh"
rm -rf -- /var/lib/frame-typec-guard

as_user() {
    runuser -u "$TARGET_USER" -- "$@"
}

write_user_file() {
    as_user sh -eu -c '
        destination=$1
        tmp=$(mktemp "$destination.XXXXXX")
        trap '\''rm -f -- "$tmp"'\'' EXIT
        cat > "$tmp"
        chmod "$2" "$tmp"
        mv -fT -- "$tmp" "$destination"
    ' sh "$1" "$2"
}

user_systemctl() {
    as_user env "XDG_RUNTIME_DIR=/run/user/$USER_UID" systemctl --user "$@"
}

if id "$TARGET_USER" >/dev/null 2>&1; then
    USER_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    USER_UID=$(id -u "$TARGET_USER")
    USER_UNIT="$USER_HOME/.config/systemd/user/usb-dac-keepalive.service"
    USER_WANTS="$USER_HOME/.config/systemd/user/default.target.wants"
    if [ "$INSTALL_KEEPALIVE" -eq 1 ]; then
        echo "--- Installing ultrasonic USB DAC keep-alive for $TARGET_USER ---"
        printf '%s\n' "$TARGET_USER" > "$BUILD/keepalive-user"
        mv -fT -- "$BUILD/keepalive-user" "$LIB/keepalive-user"
        as_user install -d -m 0755 "$USER_HOME/.local/bin" \
            "$USER_HOME/.local/share/usb-dac-keepalive" "$USER_HOME/.config/systemd/user"
        write_user_file "$USER_HOME/.local/bin/usb-dac-keepalive.sh" 0755 < "$SRC/keepalive/usb-dac-keepalive.sh"
        write_user_file "$USER_UNIT" 0644 < "$SRC/keepalive/usb-dac-keepalive.service"

        as_user python3 - "$USER_HOME/.local/share/usb-dac-keepalive/tone_21khz_m48db.raw" <<'PY'
import math
import os
from pathlib import Path
import struct
import sys
import tempfile

rate = 48000
freq = 21000.0
amp = int(round(32767 * (10.0 ** (-48.0 / 20.0))))  # ~130 (-48 dBFS)
frames = rate * 10  # 10 s click-free loop (210000 integer cycles)
buf = bytearray(frames * 4)
for i in range(frames):
    s = int(round(amp * math.sin(2.0 * math.pi * freq * i / rate)))
    struct.pack_into("<hh", buf, i * 4, s, s)

destination = Path(sys.argv[1])
with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as f:
    staged = Path(f.name)
    try:
        f.write(buf)
        f.close()
        os.chmod(staged, 0o644)
        os.replace(staged, destination)
    finally:
        staged.unlink(missing_ok=True)
PY
        if user_systemctl show-environment >/dev/null 2>&1; then
            user_systemctl daemon-reload
            user_systemctl enable usb-dac-keepalive.service
            user_systemctl restart usb-dac-keepalive.service
            user_systemctl is-active --quiet usb-dac-keepalive.service
        else
            if [ -S "/run/user/$USER_UID/systemd/private" ]; then
                echo "ERROR: Could not reach the keep-alive user manager for $TARGET_USER." >&2
                exit 1
            fi
            as_user install -d -m 0755 "$USER_WANTS"
            as_user ln -sfT -- "$USER_UNIT" "$USER_WANTS/usb-dac-keepalive.service"
            echo "Keep-alive enabled for the next login of $TARGET_USER."
        fi
    elif [ -n "$USER_HOME" ] &&
         { as_user test -f "$USER_UNIT" || as_user test -L "$USER_WANTS/usb-dac-keepalive.service"; }; then
        if user_systemctl show-environment >/dev/null 2>&1; then
            user_systemctl disable --now usb-dac-keepalive.service
        elif [ -S "/run/user/$USER_UID/systemd/private" ]; then
            echo "ERROR: Could not reach the keep-alive user manager for $TARGET_USER." >&2
            exit 1
        fi
        as_user rm -f -- "$USER_WANTS/usb-dac-keepalive.service"
    fi
fi

echo "Done! Check status anytime with: sudo /var/lib/frame-fixdacsleep/status.sh"
