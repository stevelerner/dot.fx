#!/bin/sh
# model-gamma-swarm-cpu.sh — --swarm persistent particles on model.mp4 via
# dotpipe (the raw-pipe effect host): ffmpeg decodes, dotpipe advances the
# particle simulation and renders it on black, ffmpeg encodes.
#
#   --swarm 12 40 30 25 1 \
#     12  = pitch px (mean particle spacing)
#     40  = life, mean lifespan in frames
#     30  = drift % along the local contour
#     25  = birth, % chance per frame that a free site spawns
#     1   = shape: dash (0 round, 1 dash, 2 ring, 3 cross)
#     (cap defaults to 3000)
#
# --swarm is a CPU stream stage like --vapor: it runs after the effects
# (here, after the gamma lift below) and carries state from frame to frame,
# so output is deterministic for the input sequence starting at frame 0.
# Particles are born on the subject, advected by the motion field, and fade
# out when they leave it. No GPU needed.
#
# Usage:  sh run-scripts-dotpipe/model-gamma-swarm-cpu.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 → outputvideos/model-gamma-swarm-dotpipe.mp4)
set -eu

cd "$(dirname "$0")/.."

# -- defaults (override with -i / -o) ------------------------------------
IN=inputvideos/model.mp4
OUT=outputvideos/model-gamma-swarm-dotpipe.mp4

# -- arg parse ------------------------------------------------------------
while getopts "i:o:" opt; do
  case $opt in
    i) IN=$OPTARG ;;
    o) OUT=$OPTARG ;;
    *) echo "usage: sh run-scripts-dotpipe/model-gamma-swarm-cpu.sh [-i input] [-o output]" >&2
       exit 2 ;;
  esac
done
mkdir -p "$(dirname "$OUT")"

# -- source geometry (probed once; the subject keeps its native resolution) --
W=$(ffprobe -v error -select_streams v:0 -show_entries stream=width  -of csv=p=0 "$IN")
H=$(ffprobe -v error -select_streams v:0 -show_entries stream=height  -of csv=p=0 "$IN")
R=$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$IN")

# -- the render pipeline (one logical command, three stages) --------------
# STAGE 1 — ffmpeg decode → gamma shadow lift (eq=gamma=1.5) → raw RGB24.
# STAGE 2 — dotpipe --swarm on the CPU backend (stream stage, after stage 1).
# STAGE 3 — ffmpeg encode: libx264 crf 20, yuv444p (thin marks stay safe).
ffmpeg -hide_banner -loglevel error -i "$IN" -fps_mode passthrough \
  -vf "eq=gamma=1.5" -f rawvideo -pix_fmt rgb24 - \
  | ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" \
      --swarm 12 \
      40 \
      30 \
      25 \
      1 \
  | ffmpeg -hide_banner -loglevel error -y -f rawvideo -pix_fmt rgb24 \
      -s "${W}x${H}" -r "$R" -i - \
      -c:v libx264 -preset medium -crf 20 -pix_fmt yuv444p "$OUT"
