#!/bin/sh
# tools/probe4s.sh: the HANDOFF tuning loop as one command.
# 4 s of inputvideos/model.mp4 → stage-1 filter → dotpipe (Metal) → libx264
# crf 20 yuv444p (4:2:0 mangles thin dots) → outputvideos/probe-<name>.mp4
#
#   tools/probe4s.sh <name> <stage1-filter|-> <dotpipe flags...>
#   tools/probe4s.sh A eq=gamma=2.0 --dotportal 18 70 5 100 100 800 100 360 360 100
#   IN=inputvideos/jimbots.mp4 BACKEND=cpu tools/probe4s.sh B - --dotgate 28 8 10
#
# Exit 3 if Metal was requested but fell back to CPU (sandbox blocks Metal).
set -eu
cd "$(dirname "$0")/.."
[ "$#" -ge 3 ] || { sed -n '2,10p' "$0"; exit 2; }
NAME=$1; FILTER=$2; shift 2
IN=${IN:-inputvideos/model.mp4}
BACKEND=${BACKEND:-metal}
FF=/opt/homebrew/bin/ffmpeg
FP=/opt/homebrew/bin/ffprobe
OUT=outputvideos/probe-$NAME.mp4
W=$($FP -v error -select_streams v:0 -show_entries stream=width  -of csv=p=0 "$IN")
H=$($FP -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$IN")
R=$($FP -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$IN")
VF=""; [ "$FILTER" = "-" ] || VF="-vf $FILTER"
ERR=$(mktemp)
# shellcheck disable=SC2086
$FF -hide_banner -loglevel error -t 4 -i "$IN" -fps_mode passthrough $VF -f rawvideo -pix_fmt rgb24 - \
  | RETROFX_BACKEND=$BACKEND ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" "$@" 2>"$ERR" \
  | $FF -hide_banner -loglevel error -y -f rawvideo -pix_fmt rgb24 -s "${W}x${H}" -r "$R" -i - \
      -c:v libx264 -preset medium -crf 20 -pix_fmt yuv444p "$OUT"
if [ "$BACKEND" != cpu ] && grep -q "Metal unavailable/failed" "$ERR"; then
  cat "$ERR" >&2; rm -f "$ERR"; exit 3
fi
rm -f "$ERR"
echo "$OUT"
