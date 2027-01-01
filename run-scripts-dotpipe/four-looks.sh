#!/bin/sh
# four-looks.sh — the four main looks with light trails on one input via
# looks/render.sh, joined into one picture (dotpipe --look presets, Metal only).
#
# Usage:  sh run-scripts-dotpipe/four-looks.sh [-i input] [-o output] [-g glow] [-t trails] [-q crf] [-c color] [-a] [-n]
#         (defaults: inputvideos/model.mp4 -> outputvideos/four-looks.mp4,
#          trails 1, crf 18, no glow)
# -g <glow> goes only to PFX-lines-fine and PFX-strings-hot; -t <trails>
# (0..1, default 1), -c <color> and -a/-n are passed to all four. Tall or square inputs
# join side by side; wide inputs join 2x2 (dots, lines on top; shimmer,
# glowing person below). Encode: libx264 preset slow, crf 18 (or -q),
# yuv420p, faststart, no audio.
set -eu
cd "$(dirname "$0")/.."
IN=inputvideos/model.mp4
OUT=outputvideos/four-looks.mp4
GLOW=
TRAILS=1
CRF=18
COLOR=
ANY=
NOAUTO=
while getopts "i:o:g:t:q:c:an" opt; do
  case $opt in
    i) IN=$OPTARG ;;
    o) OUT=$OPTARG ;;
    g) GLOW=$OPTARG ;;
    t) TRAILS=$OPTARG ;;
    q) CRF=$OPTARG ;;
    c) COLOR=$OPTARG ;;
    a) ANY=1 ;;
    n) NOAUTO=1 ;;
    *) echo "usage: sh run-scripts-dotpipe/four-looks.sh [-i input] [-o output] [-g glow] [-t trails] [-q crf] [-c color] [-a] [-n]" >&2; exit 2 ;;
  esac
done
case $CRF in
  ''|*[!0-9]*)
    echo "invalid -q: $CRF (0..51)" >&2; exit 2 ;;
  *)
    if [ "$CRF" -gt 51 ]; then
      echo "invalid -q: $CRF (0..51)" >&2; exit 2
    fi
    ;;
esac
case $COLOR in
  '')
    ;;
  *[!a-z0-9.]*)
    echo "invalid -c: $COLOR (a colour name or 0..360)" >&2; exit 2 ;;
esac
[ -f "$IN" ] || { echo "no such input: $IN" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"

T=$(mktemp -d /tmp/dotfx-four.XXXXXX); trap 'rm -rf "$T"' EXIT

GLOW_SET=
if [ -n "$GLOW" ]; then
  GLOW_SET="-g $GLOW"
fi
COLOR_SET=
if [ -n "$COLOR" ]; then
  COLOR_SET="-c $COLOR"
fi
ANY_SET=
if [ -n "$ANY" ]; then
  ANY_SET="-a"
fi
NOAUTO_SET=
if [ -n "$NOAUTO" ]; then
  NOAUTO_SET="-n"
fi

# shellcheck disable=SC2086
sh looks/render.sh PFX-dots-small "$T/dots.mp4" -i "$IN" -o "$T/dots.mp4" -t "$TRAILS" $COLOR_SET $ANY_SET $NOAUTO_SET
# shellcheck disable=SC2086
sh looks/render.sh PFX-lines-fine "$T/lines.mp4" -i "$IN" -o "$T/lines.mp4" -t "$TRAILS" $GLOW_SET $COLOR_SET $ANY_SET $NOAUTO_SET
# shellcheck disable=SC2086
sh looks/render.sh PFX-strings-hot "$T/strings-hot.mp4" -i "$IN" -o "$T/strings-hot.mp4" -t "$TRAILS" $GLOW_SET $COLOR_SET $ANY_SET $NOAUTO_SET
# shellcheck disable=SC2086
sh looks/render.sh PFX-glow-strings "$T/glow-strings.mp4" -i "$IN" -o "$T/glow-strings.mp4" -t "$TRAILS" $COLOR_SET $ANY_SET $NOAUTO_SET

probe() { ffprobe -v error -select_streams v:0 -show_entries "stream=$1" -of csv=p=0 "$IN"; }
W=$(probe width); H=$(probe height)
if [ "$H" -ge "$W" ]; then
  FILTER="hstack=inputs=4 [outv]"
else
  FILTER="[0:v][1:v][2:v][3:v]xstack=inputs=4:layout=0_0|w0_0|0_h0|w0_h0 [outv]"
fi
ffmpeg -nostdin -v error -y -i "$T/dots.mp4" -i "$T/lines.mp4" -i "$T/strings-hot.mp4" -i "$T/glow-strings.mp4" -filter_complex "$FILTER" -map "[outv]" -an -c:v libx264 -preset slow -crf "$CRF" -pix_fmt yuv420p -movflags +faststart "$OUT"
echo "wrote $OUT"
