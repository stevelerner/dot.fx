#!/bin/bash
# tests/01-rows.sh: spacengrave runs on Metal for frames taller than 2048 rows.
# Needs real Metal (run unsandboxed): a Metal failure fails these checks.
set -u
. "$(dirname "$0")/lib.sh"
FF=$FFMPEG
T=$(mktemp -d /tmp/rows01.XXXXXX); trap 'rm -rf "$T"' EXIT
fail=0
check() { "$@" || fail=1; }

build || exit 1
"$FF" -v error -y -i "$ROOT/testimgs/bars.ppm" -vf scale=720:1280:flags=neighbor "$T/bars-1280.ppm"
"$FF" -v error -y -i "$ROOT/testimgs/bars.ppm" -vf scale=720:2560:flags=neighbor "$T/bars-2560.ppm"
"$FF" -v error -y -i "$ROOT/testimgs/bars.ppm" -vf scale=360:4100:flags=neighbor "$T/bars-4100.ppm"
"$FF" -v error -y -ss 2 -i "$INPUT" -frames:v 1 -vf "eq=gamma=1.5,scale=1440:2560:flags=lanczos" "$T/model-2560.ppm"

R="5 85 80 68 200 78 360 100 5"
# 1. Metal, repeat runs identical, at and above the old bound (table path, with and without the second dash layer)
check verify "$T/bars-1280.ppm" --spacengrave $R
check verify "$T/bars-2560.ppm" --spacengrave $R
check verify "$T/bars-2560.ppm" --spacengrave $R 40
check verify "$T/bars-4100.ppm" --spacengrave 7 60 80 68 200 78 200 100 5 25

# 2. the approved look supersampled 2x stays on Metal (no CPU fallback), full-size output
"$FF" -v error -y -i "$T/model-2560.ppm" -f rawvideo -pix_fmt rgb24 "$T/m.raw"
RETROFX_BACKEND=metal "$ROOT/dotpipe/dotpipe" -w 1440 -h 2560 --spacengrave $R < "$T/m.raw" > "$T/m.out" 2> "$T/m.err"
rc=$?
size=$(wc -c < "$T/m.out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$size" = $((1440 * 2560 * 3)) ] && ! grep -q "Metal unavailable/failed" "$T/m.err"; then
    echo "PASS: metal 1440x2560"
else
    echo "FAIL: metal 1440x2560 (rc=$rc size=$size)"; cat "$T/m.err"; fail=1
fi

# 3. nothing else moved
if [ "${SKIP_GOLDEN:-}" = 1 ]; then
    echo "SKIP: golden (run separately)"
else
    check "$ROOT/tests/golden.sh"
fi
exit $fail
