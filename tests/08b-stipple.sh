#!/bin/bash
# tests/08b-stipple.sh: dot.portal stipple layout (blue-noise placement, tone ->
# density). Identity at layout 0, CPU/Metal parity, density follows tone, and the
# dots no longer sit on the grid lattice. Needs real Metal (run unsandboxed).
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
check() { "$@" || fail=1; }
T=$(mktemp -d /tmp/stip08b.XXXXXX); trap 'rm -rf "$T"' EXIT
FF=$FFMPEG
P="18 70 5 100 100 800 100 360 360 100"     # approved portal T (10 values)

# 1. layout 0 is today's portal; layout 1 changes it; deterministic
check identity portal --dotportal $P 0 0 0
check differs portal --dotportal $P 0 0 1
check deterministic eq=gamma=2.0 --dotportal $P 1 300 1

# 2. parity: stills and a 1 s clip, plain / with shapes / with glow
"$FF" -v error -y -i "$ROOT/testimgs/bars.ppm" -vf scale=720:1280:flags=neighbor "$T/bars.ppm"
"$FF" -v error -y -ss 2 -i "$INPUT" -frames:v 1 -vf "eq=gamma=2.0" "$T/model.ppm"
check dual "$T/bars.ppm"  --dotportal $P 0 0 1
check dual "$T/model.ppm" --dotportal $P 0 0 1
check dual "$T/model.ppm" --dotportal $P 1 300 1
check dual "$INPUT" --dotportal 14 60 5 100 60 300 60 200 40 50 2 0 1

# 3. a textured bright gradient patch on black. The patch must be the MINORITY
# (here 25% of the frame): the portal's subject is the minority side of the Otsu split.
"$FF" -v error -y -f lavfi -i "color=black:s=512x512,format=gray,geq=lum='if(between(X\,64\,319)*between(Y\,64\,319)\,160+(X-64)*95/256+12*sin(X*1.7)*sin(Y*1.3)\,0)'" \
    -frames:v 1 -pix_fmt rgb24 "$T/patch.ppm"
"$FF" -v error -y -i "$T/patch.ppm" -f rawvideo -pix_fmt rgb24 "$T/patch.raw"
render() {   # <layout> -> raw output on stdout
    RETROFX_BACKEND=cpu "$ROOT/dotpipe/dotpipe" -w 512 -h 512 --dotportal 16 25 1 100 0 200 0 360 360 0 0 0 "$1" \
        < "$T/patch.raw" 2>/dev/null
}
render 0 > "$T/grid.out"; render 1 > "$T/stip.out"
python3 - "$T/grid.out" "$T/stip.out" <<'EOF' || fail=1
import sys
W = H = 512; STEP = 8
def load(p):
    b = open(p, 'rb').read(); return [b[i * 3 + 1] > 0 for i in range(W * H)]
grid, stip = load(sys.argv[1]), load(sys.argv[2])
ok = True
# density rises with tone: lit pixels in 4 vertical bands of the patch (x 64..319)
bands = [sum(stip[y * W + x] for y in range(64, 320) for x in range(64 + 64 * k, 128 + 64 * k)) for k in range(4)]
if all(bands[k] < bands[k + 1] for k in range(3)) and bands[0] > 0:
    print("PASS: stipple density rises with tone", bands)
else:
    print("FAIL: stipple density not increasing across the gradient", bands); ok = False
# off-lattice: lit pixels spread evenly over x mod STEP and y mod STEP
def cv(lit):
    out = []
    for axis in (0, 1):
        c = [0] * STEP
        for y in range(64, 320):
            for x in range(64, 320):
                if lit[y * W + x]:
                    c[(x if axis == 0 else y) % STEP] += 1
        m = sum(c) / STEP
        out.append((sum((v - m) ** 2 for v in c) / STEP) ** 0.5 / m if m else 0.0)
    return max(out)
g, s = cv(grid), cv(stip)
if g > 0 and s < 0.5 * g:
    print(f"PASS: stipple is off-lattice (phase CV {s:.3f} vs grid {g:.3f})")
else:
    print(f"FAIL: stipple still lattice-like (phase CV {s:.3f} vs grid {g:.3f})"); ok = False
sys.exit(0 if ok else 1)
EOF

# 4. bad layout values leave the frame untouched
"$FF" -v error -y -i "$T/bars.ppm" -f rawvideo -pix_fmt rgb24 "$T/b.raw"
for be in cpu metal; do
    RETROFX_BACKEND=$be "$ROOT/dotpipe/dotpipe" -w 720 -h 1280 --dotportal $P 0 0 2 < "$T/b.raw" > "$T/bad.out" 2>/dev/null
    if cmp -s "$T/b.raw" "$T/bad.out"; then echo "PASS: layout 2 untouched ($be)"; else echo "FAIL: layout 2 changed the frame ($be)"; fail=1; fi
done

# 5. nothing else moved
if [ "${SKIP_GOLDEN:-}" = 1 ]; then
    echo "SKIP: golden (run separately)"
else
    check "$ROOT/tests/golden.sh"
fi
exit $fail
