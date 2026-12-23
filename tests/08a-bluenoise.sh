#!/bin/bash
# tests/08a-bluenoise.sh: tools/mkbluenoise.c builds, is deterministic, writes a
# header that compiles warning-free, and the tile has blue-noise properties
# (checked in Python against the generated header, the same properties the
# deleted C check asserted; stipple behaviour is checked in 08b through
# dotpipe output).
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/bn08a.XXXXXX); trap 'rm -rf "$T"' EXIT
fail=0
cc -std=c99 -O2 -Wall -Wextra -Werror -o "$T/mkbluenoise" "$ROOT/tools/mkbluenoise.c" -lm || { echo "FAIL: build tools/mkbluenoise.c"; exit 1; }
"$T/mkbluenoise" > "$T/a.h" || { echo "FAIL: tool exited non-zero"; exit 1; }
"$T/mkbluenoise" > "$T/b.h"
if cmp -s "$T/a.h" "$T/b.h"; then echo "PASS: deterministic"; else echo "FAIL: two runs differ"; fail=1; fi
grep -q 'static const uint16_t bluenoise64\[64 \* 64\]' "$T/a.h" \
    && echo "PASS: declaration" || { echo "FAIL: header lacks 'static const uint16_t bluenoise64[64 * 64]'"; fail=1; }
printf '#include <stdint.h>\n#include <stdlib.h>\n#include "%s"\nint use(void){return bluenoise64[0];}\n' "$T/a.h" > "$T/use.c"
cc -std=c99 -Wall -Wextra -Werror -c -o "$T/use.o" "$T/use.c" && echo "PASS: header compiles under -Werror" \
    || { echo "FAIL: header does not compile cleanly"; fail=1; }
python3 - "$T/a.h" <<'EOF' || fail=1
import math, re, sys
text = open(sys.argv[1]).read()
vals = [int(x) for x in re.findall(r"bluenoise64\[[^\]]*\]\s*=\s*\{([^}]*)\}", text, re.S)[0].split(",") if x.strip()]
if len(vals) != 4096:
    print(f"FAIL: bluenoise64 has {len(vals)} entries, want 4096"); sys.exit(1)
def check(cond, msg):
    print(("PASS: " if cond else "FAIL: ") + msg)
    return cond
ok = True
ok &= check(len(set(vals)) == 4096 and min(vals) == 0 and max(vals) == 4095, "permutation of 0..4095")
def min_dist(n):
    pts = [(i % 64, i // 64) for i, v in enumerate(vals) if v < n]
    best = 1e9
    for a in range(len(pts)):
        for b in range(a + 1, len(pts)):
            dx, dy = abs(pts[a][0] - pts[b][0]), abs(pts[a][1] - pts[b][1])
            if dx > 32: dx = 64 - dx
            if dy > 32: dy = 64 - dy
            best = min(best, math.hypot(dx, dy))
    return best
for n in (16, 64, 256):
    ideal = math.sqrt(2.0 * 4096.0 / (math.sqrt(3.0) * n))
    d = min_dist(n)
    ok &= check(d >= 0.5 * ideal, f"prefix {n}: min distance {d:.2f} >= 0.5 x {ideal:.2f}")
bad = 0
for wy in range(8):
    for wx in range(8):
        c = sum(1 for y in range(8) for x in range(8) if vals[(wy * 8 + y) * 64 + wx * 8 + x] < 1024)
        if c < 10 or c > 22: bad += 1
ok &= check(bad == 0, f"first 1024 ranks: 8x8 windows within 16 +- 6 ({bad} bad)")
rx = {r: 0 for r in range(4)}; ry = {r: 0 for r in range(4)}
for i, v in enumerate(vals):
    if v < 256:
        rx[(i % 64) % 4] += 1; ry[(i // 64) % 4] += 1
ok &= check(len([r for r in range(4) if rx[r]]) == 4 and len([r for r in range(4) if ry[r]]) == 4,
            "first 256 ranks not on a mod-4 lattice")
sys.exit(0 if ok else 1)
EOF
exit $fail
