#!/bin/sh
# model-reel1-looks.sh — reel 1 look sequence on model.mp4 via
# looks/table.sh + looks/seq-reel1.txt (dotpipe --look presets via table.sh, Metal only
# flags). Segments are scaled to the input's length in the seq file
# (9.13 s for model.mp4). Encode: libx264 crf 18 yuv420p (see table.sh).
#
# Usage:  sh run-scripts-dotpipe/model-reel1-looks.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-looks-reel1.mp4)
set -eu
cd "$(dirname "$0")/.."
IN=inputvideos/model.mp4
OUT=outputvideos/model-looks-reel1.mp4
while getopts "i:o:" opt; do
  case $opt in
    i) IN=$OPTARG ;;
    o) OUT=$OPTARG ;;
    *) echo "usage: sh run-scripts-dotpipe/model-reel1-looks.sh [-i input] [-o output]" >&2; exit 2 ;;
  esac
done
mkdir -p "$(dirname "$OUT")"
sh looks/table.sh looks/seq-reel1.txt "$IN" "$OUT"
