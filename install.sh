#!/bin/sh
# Install or update frame-fixDACsleep on Valve Steam Frame.
#
# Works both from a local clone and piped directly via curl:
#   curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/install.sh | sh -s -- --no-keepalive
#   sudo sh install.sh [--no-keepalive]
set -eu

REPO_RAW="${FRAME_FIXDACSLEEP_RAW_URL:-https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main}"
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
cleanup_stage() {
    if [ -n "$STAGE" ]; then rm -rf "$STAGE"; fi
    if [ -n "${FRAME_FIXDACSLEEP_CLEANUP_DIR:-}" ]; then rm -rf "$FRAME_FIXDACSLEEP_CLEANUP_DIR"; fi
    return 0
}
trap cleanup_stage EXIT

if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/guard/typec_unbind_guard.c" ]; then
    SRC="$SCRIPT_DIR"
else
    STAGE=$(mktemp -d)
    mkdir -p "$STAGE/guard" "$STAGE/keepalive"
    echo "Downloading frame-fixDACsleep files from ${REPO_RAW}..."
    for rel in \
        install.sh \
        uninstall.sh \
        status.sh \
        guard/typec_unbind_guard.c \
        guard/10-frame-fixdacsleep.conf \
        keepalive/usb-dac-keepalive.sh \
        keepalive/usb-dac-keepalive.service; do
        curl -fsSL "${REPO_RAW}/${rel}" -o "${STAGE}/${rel}"
    done
    SRC="$STAGE"
fi

TARGET_USER="${FRAME_FIXDACSLEEP_USER:-${SUDO_USER:-$(id -un)}}"
if [ "$TARGET_USER" = "root" ] && id steamos >/dev/null 2>&1; then
    TARGET_USER="steamos"
fi

if [ "$(id -u)" -ne 0 ]; then
    if [ -r /dev/tty ]; then
        # shellcheck disable=SC2086
        exec sudo env "FRAME_FIXDACSLEEP_CLEANUP_DIR=$STAGE" "FRAME_FIXDACSLEEP_USER=$TARGET_USER" sh "${SRC}/install.sh" $ARGS_SAVE </dev/tty
    else
        # shellcheck disable=SC2086
        exec sudo env "FRAME_FIXDACSLEEP_CLEANUP_DIR=$STAGE" "FRAME_FIXDACSLEEP_USER=$TARGET_USER" sh "${SRC}/install.sh" $ARGS_SAVE
    fi
fi

if ! command -v gcc >/dev/null 2>&1; then
    echo "ERROR: gcc is required to build libtypec_unbind_guard.so on the Steam Frame." >&2
    exit 1
fi

LIB=/var/lib/frame-fixdacsleep
DROPIN_DIR=/etc/systemd/system/dsp_service.service.d
DROPIN="$DROPIN_DIR/10-frame-fixdacsleep.conf"

echo "=== frame-fixDACsleep install ($(date '+%Y-%m-%d %H:%M:%S')) ==="
install -d -m 0755 "$LIB" "$DROPIN_DIR"

echo "--- Compiling libtypec_unbind_guard.so ---"
install -m 0644 -o root -g root "$SRC/guard/typec_unbind_guard.c" "$LIB/typec_unbind_guard.c"
gcc -O2 -Wall -Wextra -shared -fPIC \
    -o "$LIB/libtypec_unbind_guard.so.tmp" \
    "$LIB/typec_unbind_guard.c" -ldl -lpthread
chmod 0755 "$LIB/libtypec_unbind_guard.so.tmp"
chown root:root "$LIB/libtypec_unbind_guard.so.tmp"
mv -f "$LIB/libtypec_unbind_guard.so.tmp" "$LIB/libtypec_unbind_guard.so"

[ -f "$SRC/uninstall.sh" ] && install -m 0755 -o root -g root "$SRC/uninstall.sh" "$LIB/uninstall.sh"
[ -f "$SRC/status.sh" ] && install -m 0755 -o root -g root "$SRC/status.sh" "$LIB/status.sh"

# Clean up any legacy dev drop-in name if present
rm -f "$DROPIN_DIR/10-typec-vbus-guard.conf"
rm -rf /var/lib/frame-typec-guard

echo "--- Installing dsp_service systemd drop-in ---"
install -m 0644 -o root -g root "$SRC/guard/10-frame-fixdacsleep.conf" "$DROPIN"

systemctl daemon-reload
systemctl restart dsp_service.service
sleep 2

DSP_PID=$(pgrep -x dsp_service | head -n 1 || true)
echo "dsp_service active=$(systemctl is-active dsp_service.service 2>&1 || true) PID=${DSP_PID:-none}"
if [ -n "$DSP_PID" ] && grep -q "libtypec_unbind_guard.so" "/proc/${DSP_PID}/maps" 2>/dev/null; then
    echo "Verified: libtypec_unbind_guard.so loaded into dsp_service."
else
    echo "WARNING: libtypec_unbind_guard.so not detected in dsp_service maps." >&2
fi

if [ "$INSTALL_KEEPALIVE" -eq 1 ] && id "$TARGET_USER" >/dev/null 2>&1; then
    USER_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    USER_UID=$(id -u "$TARGET_USER")
    if [ -n "$USER_HOME" ] && [ -d "$USER_HOME" ]; then
        echo "--- Installing ultrasonic USB DAC keep-alive for user ${TARGET_USER} ---"
        install -d -m 0755 -o "$TARGET_USER" -g "$TARGET_USER" \
            "$USER_HOME/.local/bin" \
            "$USER_HOME/.local/share/usb-dac-keepalive" \
            "$USER_HOME/.config/systemd/user"

        install -m 0755 -o "$TARGET_USER" -g "$TARGET_USER" \
            "$SRC/keepalive/usb-dac-keepalive.sh" \
            "$USER_HOME/.local/bin/usb-dac-keepalive.sh"

        install -m 0644 -o "$TARGET_USER" -g "$TARGET_USER" \
            "$SRC/keepalive/usb-dac-keepalive.service" \
            "$USER_HOME/.config/systemd/user/usb-dac-keepalive.service"

        TONE_FILE="$USER_HOME/.local/share/usb-dac-keepalive/tone_21khz_m48db.raw"
        if [ ! -s "$TONE_FILE" ]; then
            python3 - "$TONE_FILE" <<'PY'
import math, struct, sys
rate = 48000
freq = 21000.0
amp = int(round(32767 * (10.0 ** (-48.0 / 20.0))))  # ~130 (-48 dBFS)
frames = rate * 10  # 10 s click-free loop (210000 integer cycles)
buf = bytearray(frames * 4)
for i in range(frames):
    s = int(round(amp * math.sin(2.0 * math.pi * freq * i / rate)))
    struct.pack_into("<hh", buf, i * 4, s, s)
with open(sys.argv[1], "wb") as f:
    f.write(buf)
PY
            chown "$TARGET_USER:$TARGET_USER" "$TONE_FILE"
            chmod 0644 "$TONE_FILE"
        fi

        if [ -d "/run/user/${USER_UID}" ]; then
            su - "$TARGET_USER" -c "XDG_RUNTIME_DIR=/run/user/${USER_UID} systemctl --user daemon-reload && XDG_RUNTIME_DIR=/run/user/${USER_UID} systemctl --user enable --now usb-dac-keepalive.service" || true
        else
            install -d -m 0755 -o "$TARGET_USER" -g "$TARGET_USER" "$USER_HOME/.config/systemd/user/default.target.wants"
            ln -sf "$USER_HOME/.config/systemd/user/usb-dac-keepalive.service" \
                   "$USER_HOME/.config/systemd/user/default.target.wants/usb-dac-keepalive.service"
        fi
    fi
fi

echo "Done! Check status anytime with: sudo /var/lib/frame-fixdacsleep/status.sh"
