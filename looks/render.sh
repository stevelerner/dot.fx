#!/bin/sh
# looks/render.sh — render one --look preset to an mp4 (dotpipe, Metal).
# Shared by run-scripts-dotpipe/model-{dots,dots-small,dots-medium,dots-large,dots-2x,lines,lines-fine,lines-2x,strings-hot,strings,waves,glitch,glow-strings}.sh.
#
#   sh looks/render.sh <preset> <default output> [-i input] [-o output] [-w width] [-s settings] [-g glow] [-t trails] [-c color] [-a] [-n]
# -a passes --subject any to dotpipe, for animals and things.
# -n passes --look-auto off to dotpipe, turning auto brightness off.
# -g <glow> multiplies the intensity of every glow layer (0..4, default 1); passed as --look-glow.
# -t <trails> leaves a fading trail of moving dots (0..1, default 0); passed as --look-trails.
# -c <color> sets the look colour (a colour name or 0..360); passed as --look-color.
#
# matte.level=0 keeps the whole scene; drop it to isolate the person.
# PFX-strings* (shimmer) has no matte stage, so matte.level=0 is left out for it.
# -w <width> resizes the input to that width first (scale=<width>:-2:flags=lanczos,
# whole even number 16..8192); the height is whatever ffmpeg makes. -s "a.b=1 c.d=2"
# adds extra --look-set settings, after matte.level=0. Without -w and -s, size and
# frame rate come from the input. Encode: libx264 crf 18 yuv420p.
set -eu
cd "$(dirname "$0")/.."
PRESET=$1; OUT=$2; shift 2
case $PRESET in
  PFX-strings*) SET= ;;
  *) SET="--look-set matte.level=0" ;;
esac
IN=inputvideos/model.mp4
WIDTH=
EXTRA=
GLOW=
TRAILS=
COLOR=
ANY=
NOAUTO=
while getopts "i:o:w:s:g:t:c:an" opt; do
  case $opt in
    i) IN=$OPTARG ;;
    o) OUT=$OPTARG ;;
    w) WIDTH=$OPTARG ;;
    s) EXTRA=$OPTARG ;;
    g) GLOW=$OPTARG ;;
    t) TRAILS=$OPTARG ;;
    c) COLOR=$OPTARG ;;
    a) ANY=1 ;;
    n) NOAUTO=1 ;;
    *) echo "usage: [-i input] [-o output] [-w width] [-s settings] [-g glow] [-t trails] [-c color] [-a] [-n]" >&2; exit 2 ;;
  esac
done
case $WIDTH in
  ''|*[!0-9]*|0[0-9]*)
    if [ -n "$WIDTH" ]; then
      echo "invalid -w: $WIDTH (whole even number 16..8192)" >&2; exit 2
    fi
    ;;
  *)
    if [ "$WIDTH" -lt 16 ] || [ "$WIDTH" -gt 8192 ] || [ $((WIDTH % 2)) -ne 0 ]; then
      echo "invalid -w: $WIDTH (whole even number 16..8192)" >&2; exit 2
    fi
    ;;
esac
case $GLOW in
  '')
    ;;
  *[!0-9.]*)
    echo "invalid -g: $GLOW (0..4)" >&2; exit 2 ;;
esac
case $TRAILS in
  '')
    ;;
  *[!0-9.]*)
    echo "invalid -t: $TRAILS (0..1)" >&2; exit 2 ;;
esac
case $COLOR in
  '')
    ;;
  *[!a-z0-9.]*)
    echo "invalid -c: $COLOR (a colour name or 0..360)" >&2; exit 2 ;;
esac
GLOW_SET=
if [ -n "$GLOW" ]; then
  GLOW_SET="--look-glow $GLOW"
fi
TRAILS_SET=
if [ -n "$TRAILS" ]; then
  TRAILS_SET="--look-trails $TRAILS"
fi
COLOR_SET=
if [ -n "$COLOR" ]; then
  COLOR_SET="--look-color $COLOR"
fi
SUBJECT_SET=
if [ -n "$ANY" ]; then
  SUBJECT_SET="--subject any"
fi
AUTO_SET=
if [ -n "$NOAUTO" ]; then
  AUTO_SET="--look-auto off"
fi
EXTRA_SET=
for token in $EXTRA; do
  EXTRA_SET="$EXTRA_SET --look-set $token"
done
[ -f "$IN" ] || { echo "no such input: $IN" >&2; exit 1; }
[ -x dotpipe/dotpipe ] || { echo "dotpipe isn't built: run make first" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"

probe() { ffprobe -v error -select_streams v:0 -show_entries "stream=$1" -of csv=p=0 "$IN"; }
W=$(probe width); H=$(probe height); R=$(probe r_frame_rate)

if [ -n "$WIDTH" ]; then
  # Ask ffmpeg for the scaled size: decode one frame, scale it, count its bytes.
  # scale=<width>:-2 picks the height, so the height here matches it exactly,
  # including odd input sizes. No height arithmetic of our own.
  BYTES=$(ffmpeg -nostdin -v error -i "$IN" -vf "scale=$WIDTH:-2:flags=lanczos" -frames:v 1 -f rawvideo -pix_fmt rgb24 - 2>/dev/null | wc -c)
  BYTES=$(printf '%s' "$BYTES" | tr -d ' ')
  case $BYTES in
    ''|*[!0-9]*)
      echo "could not probe scaled size for -w $WIDTH" >&2; exit 1 ;;
  esac
  if [ "$BYTES" -eq 0 ] || [ $((BYTES % (WIDTH * 3))) -ne 0 ]; then
    echo "could not probe scaled size for -w $WIDTH" >&2; exit 1
  fi
  H=$((BYTES / (WIDTH * 3)))
  W=$WIDTH
fi

# A failed effect must fail the script, not just leave a short video.
ERR=$(mktemp /tmp/dotfx-render.XXXXXX); trap 'rm -f "$ERR"' EXIT
VF=
if [ -n "$WIDTH" ]; then
  VF="-vf scale=$W:-2:flags=lanczos"
fi
# shellcheck disable=SC2086
ffmpeg -nostdin -v error -i "$IN" $VF -fps_mode passthrough -f rawvideo -pix_fmt rgb24 - \
  | { ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" \
        --look "$PRESET" $SET $EXTRA_SET $GLOW_SET $TRAILS_SET $COLOR_SET $SUBJECT_SET $AUTO_SET || echo failed > "$ERR"; } \
  | ffmpeg -nostdin -v error -y -f rawvideo -pix_fmt rgb24 -s "${W}x${H}" -r "$R" -i - \
      -c:v libx264 -crf 18 -pix_fmt yuv420p "$OUT"
[ ! -s "$ERR" ] || { echo "dotpipe failed, $OUT is not usable" >&2; exit 1; }
echo "wrote $OUT"
