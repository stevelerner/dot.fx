#!/bin/bash
# tools/stick-trial.sh <output.mp4> [still]
#
# 4 s of inputvideos/model.mp4 -> dotpipe curves,exposure -> stick_trial.py
# (today's dots, no follow) -> dotpipe gradmap,glow,glow,glow,qca -> libx264
# crf 20 yuv444p. All values are those of PFX-dots-small (new_base ->
# PFX-halftone -> PFX-dots-small in dotpipe/dotpipe.c), with the ccball
# stage itself replaced by stick_trial.py. The second arg, "still", is
# the fixed-grid check mode; without --flow the dots stay on the grid.
#
# Metal only: a failing stage fails the script (set -euo pipefail).
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$#" -ge 1 ] || { echo "usage: $0 <output.mp4> [still]" >&2; exit 2; }
OUT=$1
if [ "$#" -gt 1 ] && [ "$2" != "still" ]; then
    echo "usage: $0 <output.mp4> [still]" >&2; exit 2
fi
IN=inputvideos/model.mp4
FF=/opt/homebrew/bin/ffmpeg
FP=/opt/homebrew/bin/ffprobe
PY=/tmp/dotfx-venv/bin/python
[ -x "$PY" ] || PY=python3
[ -f "$IN" ] || { echo "no such input: $IN" >&2; exit 1; }
[ -x dotpipe/dotpipe ] || { echo "dotpipe isn't built: run make first" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"

W=$($FP -v error -select_streams v:0 -show_entries stream=width  -of csv=p=0 "$IN")
H=$($FP -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$IN")
R=$($FP -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$IN")

ERR1=$(mktemp); ERR2=$(mktemp); FLOW=""
trap 'rm -f "$ERR1" "$ERR2" "$FLOW"' EXIT
FLOW_ARGS=()
if [ "$#" -le 1 ]; then
    # Flow mode: build flowtest if missing or older than its source,
    # then save the movement of the same 4 s of the original video
    # (raw, before any dotpipe stage) into a temporary file.
    if [ ! -x tools/flowtest ] || [ tools/flowtest.m -nt tools/flowtest ]; then
        cc -arch arm64 -mmacosx-version-min=14.0 -std=c99 -O2 \
            -Wall -Wextra -Werror -o tools/flowtest tools/flowtest.m \
            -lm -framework Foundation -framework Vision -framework CoreVideo
    fi
    FLOW=$(mktemp)
    $FF -hide_banner -loglevel error -t 4 -i "$IN" -fps_mode passthrough \
        -f rawvideo -pix_fmt rgb24 - \
        | ./tools/flowtest "$W" "$H" --dump "$FLOW" >/dev/null
    FLOW_ARGS=(--flow "$FLOW")
    # Words in STICK_OPTS (empty by default) go to stick_trial.py after
    # --flow; word splitting is intended. "still" never reaches here.
    FLOW_ARGS+=(${STICK_OPTS:-})
fi
# Stage 1 (PFX-dots-small): curves defaults, exposure 0.5, gamma 1.5.
# Stage 2 (after ccball): gradmap stops of PFX-halftone (amount 1),
# glow#1 20/10/0.7, glow#2 40/300/0.5, glow#3 60/600/0.6, qca 100.3.
$FF -hide_banner -loglevel error -t 4 -i "$IN" -fps_mode passthrough -f rawvideo -pix_fmt rgb24 - \
    | ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" --look-stack curves,exposure \
        --look-set exposure.exposure=0.5 exposure.gamma=1.5 2>"$ERR1" \
    | "$PY" -I tools/stick_trial.py "$W" "$H" ${FLOW_ARGS[@]+"${FLOW_ARGS[@]}"} \
    | ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" --look-stack gradmap,glow,glow,glow,qca \
        --look-set gradmap.p0=0 gradmap.p1=10 gradmap.p2=0 \
            gradmap.p3=10 gradmap.p4=50 gradmap.p5=10 \
            gradmap.p6=40 gradmap.p7=140 gradmap.p8=40 \
            gradmap.p9=140 gradmap.p10=240 gradmap.p11=110 \
            gradmap.p12=220 gradmap.p13=255 gradmap.p14=190 gradmap.amount=1 \
            glow#1.threshold=20 glow#1.radius=10 glow#1.intensity=0.7 \
            glow#2.threshold=40 glow#2.radius=300 glow#2.intensity=0.5 \
            glow#3.threshold=60 glow#3.radius=600 glow#3.intensity=0.6 \
            qca.scale=100.3 2>"$ERR2" \
    | $FF -hide_banner -loglevel error -y -f rawvideo -pix_fmt rgb24 -s "${W}x${H}" -r "$R" -i - \
        -c:v libx264 -preset medium -crf 20 -pix_fmt yuv444p "$OUT"
