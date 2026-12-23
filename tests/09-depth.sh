#!/bin/bash
# tests/09-depth.sh: dot.portal depth layers (values 14 depth, 15 split).
# Identity at depth 0 / split 0, CPU/Metal parity, real effect, determinism,
# bad values leave the frame untouched, and the second layer lights pixels
# where the first layer is empty. Needs real Metal (run unsandboxed).
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
check() { "$@" || fail=1; }
T=$(mktemp -d /tmp/depth09.XXXXXX); trap 'rm -rf "$T"' EXIT
P="18 70 5 100 100 800 100 360 360 100"     # approved portal T (10 values)

# 1. depth 0 and split 0 (given or ungiven) reproduce the approved look
check identity portal --dotportal $P 0 0 0 0 0
check identity portal --dotportal $P 0 0 0 0

# 2. depth and split change the picture; deterministic
check differs portal --dotportal $P 0 0 0 50 0
check differs portal --dotportal $P 0 0 0 0 12
check differs portal --dotportal $P 1 300 0 50 8
check deterministic eq=gamma=2.0 --dotportal $P 0 0 0 50 8

# 3. CPU/Metal byte parity: stills and a 1 s clip, grid / shape / stipple
FF=$FFMPEG
"$FF" -v error -y -i "$ROOT/testimgs/bars.ppm" -vf scale=720:1280:flags=neighbor "$T/bars.ppm"
"$FF" -v error -y -ss 2 -i "$INPUT" -frames:v 1 -vf "eq=gamma=2.0" "$T/model.ppm"
check dual "$T/bars.ppm"  --dotportal $P 0 0 0 50 0
check dual "$T/model.ppm" --dotportal $P 0 0 0 50 8
check dual "$T/model.ppm" --dotportal $P 1 300 0 50 12
check dual "$T/model.ppm" --dotportal $P 0 0 1 50 0
check dual "$T/model.ppm" --dotportal $P 0 0 0 0 12
check dual "$INPUT" --dotportal 14 60 5 100 60 300 60 200 40 50 0 0 0 50 6

# 4. the second layer lights pixels where layer 1 is empty: a textured
# bright gradient patch on black (minority subject, as in 08b), depth 0
# vs depth 50 on the CPU. Layer 2's pitch (size*8/5) puts dots in the
# gaps between layer 1's grid.
"$FF" -v error -y -f lavfi -i "color=black:s=512x512,format=gray,geq=lum='if(between(X\,64\,319)*between(Y\,64\,319)\,160+(X-64)*95/256+12*sin(X*1.7)*sin(Y*1.3)\,0)'" \
    -frames:v 1 -pix_fmt rgb24 "$T/patch.ppm"
"$FF" -v error -y -i "$T/patch.ppm" -f rawvideo -pix_fmt rgb24 "$T/patch.raw"
render_depth() {   # <depth> -> raw output on stdout
    RETROFX_BACKEND=cpu "$ROOT/dotpipe/dotpipe" -w 512 -h 512 \
        --dotportal 16 25 1 100 0 200 0 360 360 0 0 0 0 "$1" 0 \
        < "$T/patch.raw" 2>/dev/null
}
render_depth 0 > "$T/depth0.out"; render_depth 50 > "$T/depth50.out"
python3 - "$T/depth0.out" "$T/depth50.out" <<'EOF' || fail=1
import sys
W = H = 512
def load(p):
    b = open(p, 'rb').read()
    return [b[i * 3 + 1] > 0 for i in range(W * H)]
one, both = load(sys.argv[1]), load(sys.argv[2])
only2 = sum(1 for a, b in zip(one, both) if b and not a)
if only2 > 100:
    print("PASS: second layer lights pixels layer 1 leaves empty", only2)
else:
    print("FAIL: second layer adds few/no pixels layer 1 leaves empty", only2); sys.exit(1)
EOF

# 5. bad depth / split values leave the frame untouched (both backends guard identically)
"$FF" -v error -y -i "$T/bars.ppm" -f rawvideo -pix_fmt rgb24 "$T/b.raw"
for args in "101 0" "-1 0" "0 -1"; do
    for be in cpu metal; do
        RETROFX_BACKEND=$be "$ROOT/dotpipe/dotpipe" -w 720 -h 1280 --dotportal $P 0 0 0 $args < "$T/b.raw" > "$T/bad.out" 2>/dev/null
        if cmp -s "$T/b.raw" "$T/bad.out"; then echo "PASS: depth/split $args untouched ($be)"; else echo "FAIL: depth/split $args changed the frame ($be)"; fail=1; fi
    done
done

# 6. nothing else moved
if [ "${SKIP_GOLDEN:-}" = 1 ]; then
    echo "SKIP: golden (run separately)"
else
    check "$ROOT/tests/golden.sh"
fi
exit $fail
