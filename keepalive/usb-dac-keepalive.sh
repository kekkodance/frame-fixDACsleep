#!/usr/bin/env bash
# Keeps USB-C audio DACs awake with an inaudible 21 kHz -48 dBFS tone so
# hardware auto-mute does not fade out the start of UI sounds (~250-300 ms).
# Waits for the selected USB sink without following moves to another output.
set -u

TONE="${HOME}/.local/share/usb-dac-keepalive/tone_21khz_m48db.raw"
STREAM=alsa_loopback_usb_dac_keepalive
export LC_ALL=C

find_usb_sink() {
    local sinks default
    sinks=$(timeout 3s pactl list sinks short) || return 1
    default=$(timeout 3s pactl get-default-sink 2>/dev/null) || default=""
    printf '%s\n' "$sinks" | awk -v default_sink="$default" '
        $2 ~ /^alsa_loopback_device\.alsa_output\.usb-/ {
            if ($2 == default_sink) selected = $2
            sole = $2
            count++
        }
        END {
            if (selected != "") print selected
            else if (count == 1) print sole
        }
    '
}

is_linked() {
    local links
    links=$(timeout 3s pw-link -lo) || return 1
    printf '%s\n' "$links" | awk -v stream="$STREAM" -v sink="$1:" '
        $1 != "|->" {
            channel = ($1 == stream ":output_FL" ? "left" :
                       ($1 == stream ":output_FR" ? "right" : ""))
        }
        $1 == "|->" && channel != "" {
            if (index($2, sink) == 1) connected[channel] = 1
            else wrong_sink = 1
        }
        END {
            if (wrong_sink) exit 2
            exit !(connected["left"] && connected["right"])
        }
    '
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
    if [ ! -f "$TONE" ] || [ ! -r "$TONE" ] || [ "$(stat -Lc '%s' "$TONE" 2>/dev/null)" != 1920000 ]; then
        echo "USB DAC keep-alive: missing or invalid 10-second PCM file" >&2
        sleep 30
        continue
    fi

    SINK=$(find_usb_sink) || SINK=""
    if [ -z "$SINK" ]; then
        sleep 3
        continue
    fi

    setsid bash -c '
        (
            trap "exit 0" PIPE TERM INT
            while [ -s "$1" ] && cat "$1"; do :; done
        ) | exec pw-cat --playback --raw --rate 48000 --channels 2 --channel-map FL,FR --format s16 \
            -P "{ node.name=$3 target.object=\"$2\" node.dont-fallback=true node.dont-move=true node.dont-reconnect=true }" -
    ' _ "$TONE" "$SINK" "$STREAM" &
    PIPE_PGID=$!

    misses=0
    linked=0
    while kill -0 "$PIPE_PGID" 2>/dev/null; do
        CUR=$(find_usb_sink) || break
        if [ "$CUR" != "$SINK" ]; then break; fi
        if is_linked "$SINK"; then
            linked=1
            misses=0
        else
            link_status=$?
            if [ "$link_status" -eq 2 ]; then
                echo "USB DAC keep-alive: unexpected playback destination" >&2
                break
            fi
            misses=$((misses + 1))
            if [ "$misses" -ge 5 ]; then
                echo "USB DAC keep-alive: both channels did not link to $SINK" >&2
                break
            fi
        fi
        sleep 2
    done
    if [ "$linked" -eq 0 ] && ! kill -0 "$PIPE_PGID" 2>/dev/null; then
        echo "USB DAC keep-alive: playback exited during startup" >&2
    fi
    cleanup_child
    sleep 3
done
