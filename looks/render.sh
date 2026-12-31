#!/bin/sh
# looks/render.sh — render one --look preset to an mp4 (dotpipe, Metal).
# Shared by run-scripts-dotpipe/model-{dots,dots-small,dots-medium,dots-large,lines,lines-fine,strings-hot,strings,waves,glitch}.sh.
#
#   sh looks/render.sh <preset> <default output> [-i input] [-o output]
#
# matte.level=0 keeps the whole scene; drop it to isolate the person.
# PFX-strings* (shimmer) has no matte stage, so matte.level=0 is left out for it.
# Size and frame rate come from the input. Encode: libx264 crf 18 yuv420p.
set -eu
cd "$(dirname "$0")/.."
PRESET=$1; OUT=$2; shift 2
case $PRESET in
  PFX-strings*) SET= ;;
  *) SET="--look-set matte.level=0" ;;
esac
IN=inputvideos/model.mp4
while getopts "i:o:" opt; do
  case $opt in
    i) IN=$OPTARG ;;
    o) OUT=$OPTARG ;;
    *) echo "usage: [-i input] [-o output]" >&2; exit 2 ;;
  esac
done
[ -f "$IN" ] || { echo "no such input: $IN" >&2; exit 1; }
[ -x dotpipe/dotpipe ] || { echo "dotpipe isn't built: run make first" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"

probe() { ffprobe -v error -select_streams v:0 -show_entries "stream=$1" -of csv=p=0 "$IN"; }
W=$(probe width); H=$(probe height); R=$(probe r_frame_rate)

# A failed effect must fail the script, not just leave a short video.
ERR=$(mktemp /tmp/dotfx-render.XXXXXX); trap 'rm -f "$ERR"' EXIT
ffmpeg -nostdin -v error -i "$IN" -fps_mode passthrough -f rawvideo -pix_fmt rgb24 - \
  | { ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" \
        --look "$PRESET" $SET || echo failed > "$ERR"; } \
  | ffmpeg -nostdin -v error -y -f rawvideo -pix_fmt rgb24 -s "${W}x${H}" -r "$R" -i - \
      -c:v libx264 -crf 18 -pix_fmt yuv420p "$OUT"
[ ! -s "$ERR" ] || { echo "dotpipe failed, $OUT is not usable" >&2; exit 1; }
echo "wrote $OUT"
