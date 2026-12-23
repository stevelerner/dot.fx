#!/bin/bash
# tests/02-engrave.sh: spacengrave on the full model.mp4 (274 frames) —
# approved recipe, invert-first, second dash layer. Repeat runs must be
# byte-identical. Needs real Metal (run unsandboxed).
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
R="5 85 80 68 200 78 360 100 5"
run() {   # <label> <stage-1 filter> <spacengrave params...>
    label=$1; f=$2; shift 2
    once() {
        "$FFMPEG" -hide_banner -loglevel error -nostdin -i "$INPUT" -fps_mode passthrough -vf "$f" \
            -f rawvideo -pix_fmt rgb24 - 2>/dev/null \
          | "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --spacengrave "$@" 2>/dev/null \
          | shasum -a 256 | cut -d' ' -f1
    }
    a=$(once); b=$(once)
    if [ -n "$a" ] && [ "$a" = "$b" ]; then
        echo "PASS: $label (274 frames, repeat runs identical)"
    else
        echo "FAIL: $label: repeat runs differ ($a vs $b)"; fail=1
    fi
}
run "approved"        eq=gamma=1.5        $R
run "invert-first"    eq=gamma=1.5,negate $R
run "texture 40"      eq=gamma=1.5        $R 40
exit $fail
