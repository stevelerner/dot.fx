#!/bin/bash
# tests/02-engrave-dual.sh: spacengrave CPU/Metal byte parity on the full
# model.mp4 (274 frames) — approved recipe, invert-first, second dash layer.
# Needs real Metal (run unsandboxed). The contour path (per-pixel stroke
# math in the kernel) is rebuilt in step 5 and its parity is checked there.
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
R="5 85 80 68 200 78 360 100 5"
run() {   # <label> <stage-1 filter> <spacengrave params...>
    label=$1; f=$2; shift 2
    err=$("$FFMPEG" -hide_banner -loglevel error -i "$INPUT" -fps_mode passthrough -vf "$f" \
            -f rawvideo -pix_fmt rgb24 - \
          | RETROFX_BACKEND=dual "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --spacengrave "$@" \
            2>&1 >/dev/null)
    n=$(printf '%s\n' "$err" | grep -c MISMATCH)
    if printf '%s' "$err" | grep -q "Metal unavailable/failed"; then
        echo "FAIL: $label: Metal unavailable (run unsandboxed)"; fail=1
    elif [ "$n" -eq 0 ]; then
        echo "PASS: $label (274 frames byte-identical)"
    else
        echo "FAIL: $label: $n frames MISMATCH"; printf '%s\n' "$err" | grep MISMATCH | head -3; fail=1
    fi
}
run "approved"        eq=gamma=1.5        $R
run "invert-first"    eq=gamma=1.5,negate $R
run "texture 40"      eq=gamma=1.5        $R 40
exit $fail
