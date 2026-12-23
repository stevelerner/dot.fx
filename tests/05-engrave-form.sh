#!/bin/bash
# tests/05-engrave-form.sh: spacengrave contour (level-set strokes) + density.
# Identity at 0, full-clip repeat-run equality (274 frames), real effect,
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

# 3. repeat runs identical over the whole clip
clip_repeat() {   # <label> <filter> <spacengrave params...>
    label=$1; f=$2; shift 2
    once() {
        "$FFMPEG" -hide_banner -loglevel error -nostdin -i "$INPUT" -fps_mode passthrough -vf "$f" \
            -f rawvideo -pix_fmt rgb24 - 2>/dev/null \
          | "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --spacengrave "$@" 2>/dev/null \
          | shasum -a 256 | cut -d' ' -f1
    }
    a=$(once); b=$(once)
    if [ -n "$a" ] && [ "$a" = "$b" ]; then
        echo "PASS: repeat $label (274 frames)"
    else
        echo "FAIL: repeat $label: runs differ ($a vs $b)"; fail=1
    fi
}
clip_repeat "contour 100"            eq=gamma=1.5        $R 0 100
clip_repeat "contour 60 density 60"  eq=gamma=1.5,negate $R 0 60 60
clip_repeat "contour 100 texture 40" eq=gamma=1.5        $R 40 100 30

# 4. nothing else moved
if [ "${SKIP_GOLDEN:-}" = 1 ]; then
    echo "SKIP: golden (run separately)"
else
    check "$ROOT/tests/golden.sh"
fi
exit $fail
