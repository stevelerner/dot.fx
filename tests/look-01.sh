#!/bin/bash
# tests/look-01.sh: pointwise --look stages (curves, exposure, transform,
# tint, qca) on synthetic PPM fixtures, measured with numpy.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look01.XXXXXX); trap 'rm -rf "$T"' EXIT
PY=/Volumes/external/code/repos/plans/dot.fx-looks/.venv/bin/python

"$PY" - "$ROOT/dotpipe/dotpipe" "$T" <<'EOF' || fail=1
import subprocess, sys
import numpy as np
BIN, T = sys.argv[1], sys.argv[2]
def run(flags, w, h, data):
    p = subprocess.run([BIN, '-w', str(w), '-h', str(h), '--fps', '30', *flags],
                       input=data, capture_output=True)
    if p.returncode != 0:
        print("FAIL: dotpipe", flags, p.stderr.decode()[:300]); sys.exit(1)
    assert len(p.stdout) == w*h*3, (len(p.stdout), w, h)
    return np.frombuffer(p.stdout, np.uint8).reshape(h, w, 3).astype(np.float32)
def grey(v, w=64, h=64):
    return np.full((h, w, 3), v, np.uint8).tobytes()
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and cond

# identity params are exact (curves with diagonal points, exposure 0/0/1,
# transform 100, tint amount 0, qca 100)
data = grey(128)
for flags, name in [
    (['--look-stack', 'curves',
      '--look-set', 'curves.pt0x=0', 'curves.pt0y=0', 'curves.pt1x=0.333333',
      'curves.pt1y=0.333333', 'curves.pt2x=0.666667', 'curves.pt2y=0.666667',
      'curves.pt3x=1', 'curves.pt3y=1', 'curves.blue_off=0'], 'curves identity'),
    (['--look-stack', 'exposure'], 'exposure 0/0/1 identity'),
    (['--look-stack', 'transform'], 'transform 100 identity'),
    (['--look-stack', 'tint', '--look-set', 'tint.amount=0'], 'tint amount 0 identity'),
    (['--look-stack', 'qca'], 'qca 100 identity'),
]:
    check(name, np.array_equal(run(flags, 64, 64, data), np.full((64, 64, 3), 128, np.float32)))
# curve point maps as set: pt1 (0.5, 0.25) -> grey 128 -> ~64
out = run(['--look-stack', 'curves', '--look-set', 'curves.pt0x=0', 'curves.pt0y=0',
           'curves.pt1x=0.5', 'curves.pt1y=0.25', 'curves.pt2x=1', 'curves.pt2y=1',
           'curves.blue_off=0'], 64, 64, grey(128))
check(f"curve pt1 (0.5,0.25): grey 128 -> {out[0,0,0]:.0f} (expect 64 +- 1)", abs(out[0,0,0] - 64) <= 1)
# tint black/white ends exact: amount 1, black 0, white 255 -> grey = luma
out = run(['--look-stack', 'tint', '--look-set', 'tint.black_r=0', 'tint.black_g=0',
           'tint.black_b=0', 'tint.white_r=255', 'tint.white_g=255', 'tint.white_b=255',
           'tint.amount=1'], 8, 8, grey(77, 8, 8))
check("tint ends: grey 77 -> 77 grey", np.all(out == 77))
# tint colour ends: black (255,0,0), white (0,255,0), amount 1: grey 0 -> red, grey 255 -> green
check("tint black end -> red",
      np.allclose(run(['--look-stack', 'tint', '--look-set', 'tint.black_r=255',
                       'tint.black_g=0', 'tint.black_b=0', 'tint.white_r=0',
                       'tint.white_g=255', 'tint.white_b=0', 'tint.amount=1'], 8, 8, grey(0, 8, 8)),
                  np.array([255., 0., 0.]), atol=1))
check("tint white end -> green",
      np.allclose(run(['--look-stack', 'tint', '--look-set', 'tint.black_r=255',
                       'tint.black_g=0', 'tint.black_b=0', 'tint.white_r=0',
                       'tint.white_g=255', 'tint.white_b=0', 'tint.amount=1'], 8, 8, grey(255, 8, 8)),
                  np.array([0., 255., 0.]), atol=1))
# qca: white line at x=0.9*W moves R and B in opposite directions, G fixed
W, H = 200, 32
img = np.zeros((H, W, 3), np.uint8); img[:, 180] = 255
out = run(['--look-stack', 'qca', '--look-set', 'qca.scale=110'], W, H, img.tobytes())
def centroid(ch):
    wts = out[:, :, ch]
    return float((np.arange(W) * wts.sum(axis=0)).sum() / max(wts.sum(), 1))
cr, cg, cb = centroid(0), centroid(1), centroid(2)
check(f"qca: G centroid {cg:.1f} stays at 180 (+-1)", abs(cg - 180) <= 1)
check(f"qca: R centroid {cr:.1f} moves outward (>182)", cr > 182)
check(f"qca: B centroid {cb:.1f} moves inward (<178)", cb < 178)
sys.exit(0 if ok else 1)
EOF
exit $fail
