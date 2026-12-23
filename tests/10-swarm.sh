#!/bin/bash
# tests/10-swarm.sh: --swarm persistent particles. Absent flag = golden,
# deterministic over the 4 s clip, particles travel WITH the subject (identity,
# not re-placement), population bounded by cap.
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
check() { "$@" || fail=1; }
T=$(mktemp -d /tmp/swarm10.XXXXXX); trap 'rm -rf "$T"' EXIT
FF=$FFMPEG

# 1. deterministic on the real clip (state from frame 0), with marks and vapor after it
check deterministic eq=gamma=1.5 --swarm 12 40 30 25 1
check deterministic eq=gamma=1.5 --swarm 10 30 0 40 2 --vapor 2 95 60 90

# 2. a textured disc moving right 4 px/frame on black, 40 frames
"$FF" -v error -y -f lavfi -i "color=black:s=480x480:r=30,format=gray,geq=lum='if(lt(hypot(X-(120+4*N)\,Y-240)\,110)\,150+60*sin((X-4*N)*0.5)*sin(Y*0.5)\,0)'" \
    -frames:v 40 -pix_fmt rgb24 -f rawvideo "$T/disc.raw"
SWARM_DEBUG=1 RETROFX_BACKEND=metal "$ROOT/dotpipe/dotpipe" -w 480 -h 480 --swarm 12 60 0 30 0 3000 \
    < "$T/disc.raw" > "$T/disc.out" 2> "$T/disc.err"
python3 - "$T/disc.err" "$T/disc.out" <<'EOF' || fail=1
import re, sys
rows = [tuple(map(float, m.groups())) for m in
        (re.search(r"swarm f=(\d+) alive=(\d+) vx=(-?[\d.]+) vy=(-?[\d.]+)", l) for l in open(sys.argv[1])) if m]
ok = True
if len(rows) != 40:
    print(f"FAIL: expected 40 SWARM_DEBUG lines, got {len(rows)}"); sys.exit(1)
late = [r for r in rows if r[0] >= 15]
vx = sum(r[2] for r in late) / len(late); vy = sum(r[3] for r in late) / len(late)
if 3.2 <= vx <= 4.8 and abs(vy) <= 0.8:
    print(f"PASS: particles travel with the disc (mean v = {vx:.2f}, {vy:.2f}; disc 4, 0)")
else:
    print(f"FAIL: particle mean velocity {vx:.2f}, {vy:.2f}; disc moves 4, 0"); ok = False
alive = [int(r[1]) for r in rows]
if min(alive[5:]) > 0 and max(alive) <= 3000:
    print(f"PASS: population alive {min(alive[5:])}..{max(alive)} within cap 3000")
else:
    print(f"FAIL: population {min(alive)}..{max(alive)} (cap 3000)"); ok = False
b = open(sys.argv[2], 'rb').read()
if len(b) != 480 * 480 * 3 * 40:
    print(f"FAIL: output is {len(b)} bytes, want 40 frames"); ok = False
else:
    lit = sum(1 for i in range(1, len(b), 3) if b[i] > 0)
    print("PASS: particles drawn" if lit > 0 else "FAIL: nothing drawn"); ok = ok and lit > 0
sys.exit(0 if ok else 1)
EOF

# 3. bad parameters are rejected (exit non-zero, nothing silently drawn)
if RETROFX_BACKEND=metal "$ROOT/dotpipe/dotpipe" -w 480 -h 480 --swarm 2 60 0 30 < "$T/disc.raw" > /dev/null 2>&1; then
    echo "FAIL: pitch 2 accepted"; fail=1; else echo "PASS: pitch < 4 rejected"; fi

# 4. nothing else moved
if [ "${SKIP_GOLDEN:-}" = 1 ]; then
    echo "SKIP: golden (run separately)"
else
    check "$ROOT/tests/golden.sh"
fi
exit $fail
