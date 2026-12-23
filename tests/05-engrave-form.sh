#!/bin/bash
# tests/05-engrave-form.sh: spacengrave contour (level-set strokes) + density.
# Identity at 0, full-clip CPU/Metal byte parity (274 frames), real effect,
# determinism. Needs real Metal (run unsandboxed).
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
check() { "$@" || fail=1; }
R="5 85 80 68 200 78 360 100 5"

# 1. new dials at 0 reproduce the approved look byte-for-byte
check identity engrave --spacengrave $R 0 0 0
check identity engrave --spacengrave $R 0 0 60     # density without contour does nothing

# 2. they change the picture when on
check differs engrave --spacengrave $R 0 100
D100=$(run_hash eq=gamma=1.5 --spacengrave $R 0 100 0)
D160=$(run_hash eq=gamma=1.5 --spacengrave $R 0 100 60)
if [ "$D100" != "$D160" ]; then echo "PASS: density changes contour output"; else echo "FAIL: density has no effect"; fail=1; fi
check deterministic eq=gamma=1.5 --spacengrave $R 0 60 40

# 3. CPU/Metal parity over the whole clip (the old contour path drifted on 173/274 frames)
dualclip() {   # <label> <filter> <spacengrave params...>
    label=$1; f=$2; shift 2
    err=$("$FFMPEG" -hide_banner -loglevel error -i "$INPUT" -fps_mode passthrough -vf "$f" \
            -f rawvideo -pix_fmt rgb24 - \
          | RETROFX_BACKEND=dual "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --spacengrave "$@" 2>&1 >/dev/null)
    n=$(printf '%s\n' "$err" | grep -c MISMATCH)
    if printf '%s' "$err" | grep -q "Metal unavailable/failed"; then echo "FAIL: $label: Metal unavailable"; fail=1
    elif [ "$n" -eq 0 ]; then echo "PASS: dual $label (274 frames)"
    else echo "FAIL: dual $label: $n frames MISMATCH"; fail=1; fi
}
dualclip "contour 100"            eq=gamma=1.5        $R 0 100
dualclip "contour 60 density 60"  eq=gamma=1.5,negate $R 0 60 60
dualclip "contour 100 texture 40" eq=gamma=1.5        $R 40 100 30

# 4. nothing else moved
if [ "${SKIP_GOLDEN:-}" = 1 ]; then
    echo "SKIP: golden (run separately)"
else
    check "$ROOT/tests/golden.sh"
fi
exit $fail
