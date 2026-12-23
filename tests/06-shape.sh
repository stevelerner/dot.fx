#!/bin/bash
# tests/06-shape.sh: dot.portal mark shapes (dash / ring / cross oriented along
# the local contour). Identity at shape 0, CPU/Metal parity, real effect,
# determinism, and dashes actually align with the image's contours.
# Needs real Metal (run unsandboxed).
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
check() { "$@" || fail=1; }
T=$(mktemp -d /tmp/shape06.XXXXXX); trap 'rm -rf "$T"' EXIT
P="18 70 5 100 100 800 100 360 360 100"     # approved portal T

# 1. shape 0 (and an ungiven / any aspect) reproduces the approved look byte-for-byte
check identity portal --dotportal $P 0
check identity portal --dotportal $P 0 400

# 2. each shape changes the picture; deterministic
for s in 1 2 3; do check differs portal --dotportal $P $s; done
check deterministic eq=gamma=2.0 --dotportal $P 3 250

# 3. CPU/Metal byte parity: stills and a 1 s clip, with and without glow
FF=$FFMPEG
"$FF" -v error -y -i "$ROOT/testimgs/bars.ppm" -vf scale=720:1280:flags=neighbor "$T/bars.ppm"
"$FF" -v error -y -ss 2 -i "$INPUT" -frames:v 1 -vf "eq=gamma=2.0" "$T/model.ppm"
for s in 1 2 3; do
    check dual "$T/bars.ppm"  --dotportal $P $s
    check dual "$T/model.ppm" --dotportal $P $s 300
done
check dual "$T/model.ppm" --dotportal 18 70 5 100 100 800 0 360 360 100 1 500
check dual "$INPUT" --dotportal 14 60 5 100 60 300 60 200 40 50 3 200

# 4. orientation: on vertical stripes (contours run along y) dashes are tall, so the
# output changes less going down than going across; horizontal stripes: the reverse.
"$FF" -v error -y -f lavfi -i "color=black:s=256x256,format=gray,geq=lum='128+110*sin(X*0.35)'" -frames:v 1 -pix_fmt rgb24 "$T/vs.ppm"
"$FF" -v error -y -f lavfi -i "color=black:s=256x256,format=gray,geq=lum='128+110*sin(Y*0.35)'" -frames:v 1 -pix_fmt rgb24 "$T/hs.ppm"
orient() {   # <ppm> -> prints "dy_change dx_change" of the shape-1 render
    "$FF" -v error -y -i "$1" -f rawvideo -pix_fmt rgb24 "$T/o.raw"
    RETROFX_BACKEND=cpu "$ROOT/dotpipe/dotpipe" -w 256 -h 256 --dotportal 16 60 1 0 0 200 0 360 360 0 1 400 \
        < "$T/o.raw" > "$T/o.out" 2>/dev/null
    python3 - "$T/o.out" <<'EOF'
import sys
b = open(sys.argv[1], 'rb').read(); W = H = 256
g = [b[i * 3 + 1] for i in range(W * H)]
dy = sum(abs(g[y * W + x] - g[(y + 1) * W + x]) for y in range(H - 1) for x in range(W))
dx = sum(abs(g[y * W + x] - g[y * W + x + 1]) for y in range(H) for x in range(W - 1))
print(dy, dx)
EOF
}
read vdy vdx < <(orient "$T/vs.ppm")
read hdy hdx < <(orient "$T/hs.ppm")
if [ "$vdy" -gt 0 ] && [ "$vdx" -gt 0 ] && [ "$vdy" -lt "$vdx" ]; then echo "PASS: vertical stripes -> vertical dashes ($vdy < $vdx)"
else echo "FAIL: vertical stripes: change down $vdy not below change across $vdx"; fail=1; fi
if [ "$hdy" -gt 0 ] && [ "$hdx" -gt 0 ] && [ "$hdx" -lt "$hdy" ]; then echo "PASS: horizontal stripes -> horizontal dashes ($hdx < $hdy)"
else echo "FAIL: horizontal stripes: change across $hdx not below change down $hdy"; fail=1; fi

# 5. bad shape values leave the frame untouched (both backends guard identically)
"$FF" -v error -y -i "$T/bars.ppm" -f rawvideo -pix_fmt rgb24 "$T/b.raw"
for s in 4 9; do
    for be in cpu metal; do
        RETROFX_BACKEND=$be "$ROOT/dotpipe/dotpipe" -w 720 -h 1280 --dotportal $P $s < "$T/b.raw" > "$T/bad.out" 2>/dev/null
        if cmp -s "$T/b.raw" "$T/bad.out"; then echo "PASS: shape $s untouched ($be)"; else echo "FAIL: shape $s changed the frame ($be)"; fail=1; fi
    done
done

# 6. nothing else moved
if [ "${SKIP_GOLDEN:-}" = 1 ]; then
    echo "SKIP: golden (run separately)"
else
    check "$ROOT/tests/golden.sh"
fi
exit $fail
