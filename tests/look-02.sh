#!/bin/bash
# tests/look-02.sh: glow stage (pyramid blur). White disc on black:
# core clipped, ring falls off monotonically, radius doubles half-width;
# threshold 100% = no change. Then reports the T1 three-glow metric on
# model.mp4 (no pass required yet).
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look02.XXXXXX); trap 'rm -rf "$T"' EXIT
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
    assert len(p.stdout) == w*h*3, len(p.stdout)
    return np.frombuffer(p.stdout, np.uint8).reshape(h, w, 3).astype(np.float32)
def disc(w=256, h=256, r=30, cx=128, cy=128):
    yy, xx = np.mgrid[0:h, 0:w]
    img = np.where((xx-cx)**2 + (yy-cy)**2 < r*r, 255, 0).astype(np.uint8)
    return np.stack([img]*3, axis=-1).tobytes()
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and cond

# core clipped at 255
out = run(['--look-stack', 'glow', '--look-set', 'glow.threshold=20',
           'glow.radius=20', 'glow.intensity=1.0'], 256, 256, disc())
check(f"glow core clipped ({out[128,128,0]:.0f})", out[128,128,0] == 255)
# ring falls off monotonically away from the disc edge (row through centre)
prof = out[128, :, 0]
edge = 128 + 30  # disc edge
check("ring falls off monotonically", np.all(np.diff(prof[edge:edge+40]) <= 0.5))
# radius doubles the half-width (measured at 1920 wide, where AE
# radius units are 1:1 with px)
def half_width(radius):
    out = run(['--look-stack', 'glow', '--look-set', 'glow.threshold=20',
               f'glow.radius={radius}', 'glow.intensity=1.0'], 1920, 1080, disc(1920, 1080, 60, 960, 540))
    row = out[540, :, 0]
    edge = 960 + 60
    target = row[edge + 1] / 2.0
    xs = np.where(row[edge:] < target)[0]
    return xs[0] if len(xs) else 99
hw1, hw2 = half_width(20), half_width(40)
check(f"radius doubles half-width (r20 {hw1}px, r40 {hw2}px, ratio {hw2/max(hw1,1):.2f})",
      hw1 > 0 and 1.6 <= hw2 / hw1 <= 2.5)
# threshold 100% = no change
check("threshold 100% = no change",
      np.array_equal(run(['--look-stack', 'glow', '--look-set', 'glow.threshold=100',
                          'glow.radius=20', 'glow.intensity=1.0'], 64, 64,
                         np.full((64, 64, 3), 128, np.uint8).tobytes()),
                     np.full((64, 64, 3), 128, np.float32)))
# wide glow (pyramid, level 3) on flat 200: threshold applied once, so
# excess (200-153)/0.4 * 1.3 lifts the centre to 255 (was identity bug)
out = run(['--look-stack', 'glow', '--look-set', 'glow.threshold=60',
           'glow.radius=600', 'glow.intensity=1.3'], 256, 256,
          np.full((256, 256, 3), 200, np.uint8).tobytes())
check(f"wide glow flat 200 centre (got {out[128,128,0]:.0f})", out[128,128,0] == 255)
# glow#n addresses only the n-th glow stage: #1 identity + #2 tight glow
# must equal a single tight glow byte-for-byte
single = run(['--look-stack', 'glow', '--look-set', 'glow.threshold=20',
              'glow.radius=20', 'glow.intensity=1.0'], 256, 256, disc())
indexed = run(['--look-stack', 'glow,glow', '--look-set', 'glow#1.threshold=100',
               '--look-set', 'glow#2.threshold=20', 'glow#2.radius=20',
               'glow#2.intensity=1.0'], 256, 256, disc())
check("glow#n addresses one stage", np.array_equal(single, indexed))
sys.exit(0 if ok else 1)
EOF
exit $fail
