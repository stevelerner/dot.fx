#!/bin/sh
# looks/table.sh — render a look table to one mp4 (dotpipe --look, Metal only).
#
#   sh looks/table.sh <table> <input> <output>
#
# Table lines:  start end treatment colour [strobe]
#   treatment: T1 T2 T3 T4 T5 T6 T7
#   colour:    kept for table compatibility; presets carry their own tint
#              (e.g. T1 is the green preset regardless of the colour column)
#   strobe:    period:amp (e.g. 7:0.5) -- 2-frame brightness pulses as an
#              animated exposure in Metal (--look-anim, hold keyframes;
#              base 0.5, boost 0.5+3*amp, approximating the old eq
#              additive boost). No ffmpeg look work.
# Times are used as given (the shipped seq-*.txt files are already scaled
# to model.mp4's 9.13 s); segment boundaries are snapped to whole frames.
# Each segment is decoded to raw RGB24, run through dotpipe, and re-encoded
# (libx264 crf 18 yuv420p); segments are concatenated losslessly (-c copy).
set -eu

DIR=$(cd "$(dirname "$0")" && pwd)
FF=/opt/homebrew/bin/ffmpeg
FP=/opt/homebrew/bin/ffprobe
[ "$#" -eq 3 ] || { echo "usage: sh looks/table.sh <table> <input> <output>" >&2; exit 2; }
TABLE=$1; IN=$2; OUT=$3

look_preset() {  # treatment -> --look preset name
    case $1 in
        T1|T2|T3|T4|T5|T6|T7) echo "$1" ;;
        *) echo "unknown treatment: $1" >&2; exit 1 ;;
    esac
}

strobe_anim() {  # period amp nframes -> --look-anim token (hold keyframes)
    awk -v per="$1" -v amp="$2" -v n="$3" 'BEGIN {
        base = 0.5; boost = 0.5 + 3 * amp; prev = ""; out = "";
        for (f = 0; f < n; f++) {
            v = ((f % per) >= per - 2) ? boost : base;
            if (v != prev) { out = out (out ? "," : "") sprintf("%d:%g:hold", f, v); prev = v; }
        }
        print "exposure.exposure=" out;
    }'
}

# Probe geometry (segments are rendered at the input's resolution).
W=$($FP -v error -select_streams v:0 -show_entries stream=width -of csv=p=0 "$IN")
H=$($FP -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$IN")
FPS=$($FP -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$IN")
case $FPS in */*) FPS=$(awk -v n="${FPS%%/*}" -v d="${FPS##*/}" 'BEGIN { printf "%.6f", n/d }') ;; esac
SCALE=1

TMP=$(mktemp -d /tmp/dotfx-table.XXXXXX); trap 'rm -rf "$TMP"' EXIT
LIST=$TMP/list.txt; : > "$LIST"
i=0
while read -r start end treat colour strobe rest; do
    case $start in ''|'#'*) continue ;; esac
    sf=$(awk -v s="$start" -v sc="$SCALE" -v fps="$FPS" 'BEGIN { printf "%d", s*sc*fps + 0.5 }')
    ef=$(awk -v s="$end" -v sc="$SCALE" -v fps="$FPS" 'BEGIN { printf "%d", s*sc*fps + 0.5 }')
    [ "$ef" -le "$sf" ] && continue
    t0=$(awk -v f="$sf" -v fps="$FPS" 'BEGIN { printf "%.6f", f/fps }')
    dur=$(awk -v f="$((ef - sf))" -v fps="$FPS" 'BEGIN { printf "%.6f", f/fps }')
    preset=$(look_preset "$treat")
    seg=$TMP/seg$i.mp4
    if [ -n "${strobe:-}" ]; then
        anim="--look-anim $(strobe_anim "${strobe%%:*}" "${strobe##*:}" $((ef - sf)))"
    else
        anim=""
    fi
    # shellcheck disable=SC2086
    "$FF" -hide_banner -nostdin -loglevel error -y -ss "$t0" -t "$dur" -i "$IN" \
        -f rawvideo -pix_fmt rgb24 - \
        | ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$FPS" --look "$preset" $anim \
        | "$FF" -hide_banner -loglevel error -nostdin -y -f rawvideo -pix_fmt rgb24 \
            -s "${W}x${H}" -r "$FPS" -i - \
            -an -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p "$seg"
    printf "file '%s'\n" "$seg" >> "$LIST"
    i=$((i + 1))
done < "$TABLE"
[ "$i" -gt 0 ] || { echo "no segments in $TABLE" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"
"$FF" -hide_banner -loglevel error -y -f concat -safe 0 -i "$LIST" -c copy "$OUT"
