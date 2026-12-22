#!/usr/bin/env bash
# Keeps USB-C audio DACs awake with an inaudible 21 kHz -48 dBFS tone so
# hardware auto-mute does not fade out the start of UI sounds (~250-300 ms).
# Targets only USB sinks (node.dont-fallback=true) so built-in speakers are untouched.
set -u

TONE="${HOME}/.local/share/usb-dac-keepalive/tone_21khz_m48db.raw"

find_usb_sink() {
    pactl list sinks short 2>/dev/null \
        | awk '$2 ~ /^alsa_loopback_device\.alsa_output\.usb-/ { print $2; exit }'
}

is_linked() {
    pw-link -l 2>/dev/null | grep -q "alsa_loopback_usb_dac_keepalive:output_FL"
}

cleanup_child() {
    if [ -n "${PIPE_PGID:-}" ]; then
        kill -- -"$PIPE_PGID" 2>/dev/null || true
        wait 2>/dev/null || true
        PIPE_PGID=""
    fi
}
trap 'cleanup_child; exit 0' TERM INT

while true; do
    if [ ! -r "$TONE" ]; then
        sleep 5
        continue
    fi

    SINK="$(find_usb_sink)"
    if [ -z "$SINK" ]; then
        sleep 3
        continue
    fi

    setsid bash -c '
        (
            trap "exit 0" PIPE TERM INT
            while cat "$1"; do :; done
        ) 2>/dev/null | exec pw-cat --playback --raw --rate 48000 --channels 2 --channel-map FL,FR --format s16 \
            -P "{ node.name=alsa_loopback_usb_dac_keepalive target.object=\"$2\" node.dont-fallback=true node.linger=true }" - \
            >/dev/null 2>&1
    ' _ "$TONE" "$SINK" &
    PIPE_PGID=$!

    sleep 2
    while kill -0 "$PIPE_PGID" 2>/dev/null; do
        CUR="$(find_usb_sink)"
        if [ "$CUR" != "$SINK" ] || ! is_linked; then
            cleanup_child
            break
        fi
        sleep 3
    done
    cleanup_child
    sleep 1
done
