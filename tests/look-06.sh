#!/bin/bash
# tests/look-06.sh: v5 stages -- gradmap, contour (in ccball), pulse,
# rowtear, rgbdots, scan, sparkle. Flat/gradient fixtures; off values
# are identity, on values move pixels in the expected direction.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look06.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python

"$PY" - "$ROOT/dotpipe/dotpipe" <<'EOF' || fail=1
import subprocess, sys
import numpy as np
BIN = sys.argv[1]
def run(flags, w, h, data):
    p = subprocess.run([BIN, '-w', str(w), '-h', str(h), '--fps', '30', *flags],
                       input=data, capture_output=True)
    if p.returncode != 0:
        print("FAIL: dotpipe", flags, p.stderr.decode()[:300]); sys.exit(1)
    raw = np.frombuffer(p.stdout, np.uint8)
    assert len(raw) % (w*h*3) == 0, len(raw)
    return raw.reshape(-1, h, w, 3).astype(np.float32)
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and cond

grey = np.full((128, 128, 3), 128, np.uint8).tobytes()
# gradmap amount 0 = identity; amount 1 on black -> stop0 (0), on white -> stop4
out = run(['--look-stack', 'gradmap', '--look-set', 'gradmap.amount=0'], 128, 128, grey)
check("gradmap amount 0 = identity", np.array_equal(out[0], np.full((128,128,3), 128.0)))
black = np.zeros((128, 128, 3), np.uint8).tobytes()
white = np.full((128, 128, 3), 255, np.uint8).tobytes()
out = run(['--look-stack', 'gradmap', '--look-set', 'gradmap.amount=1'], 128, 128, black)
check("gradmap black -> stop0 (0)", np.all(out[0] == 0))
out = run(['--look-stack', 'gradmap', '--look-set', 'gradmap.amount=1'], 128, 128, white)
check("gradmap white -> stop4 (255)", np.all(out[0] == 255))
# pulse depth 0 = identity; depth > 0: frame 0 (phase 0) identity, later frames differ
out = run(['--look-stack', 'pulse', '--look-set', 'pulse.period=1', 'pulse.depth=0.5'], 128, 128, grey*31)
check("pulse depth 0.5 frame 0 = identity", np.all(out[0] == 128))
check("pulse moves later frames", not np.array_equal(out[0], out[7]))
out = run(['--look-stack', 'pulse', '--look-set', 'pulse.period=1', 'pulse.depth=0'], 128, 128, grey*31)
check("pulse depth 0 = identity all frames", np.all(out == 128))
# contour: amp 0 = plain ccball; amp > 0 bends dots (differs) and ripples (frames differ)
base = ['--look-stack', 'ccball', '--look-set', 'ccball.pitch_px=3.6', 'ccball.size=110',
        'ccball.shading=-50', 'ccball.displace=58']
a = run(base + ['ccball.contour_amp=0'], 128, 128, grey)
b = run(base + ['ccball.contour_amp=14', 'ccball.contour_period=110',
                'ccball.contour_speed=0.45', 'ccball.contour_weight=1.2'], 128, 128, grey)
check("contour amp > 0 differs from amp 0", not np.array_equal(a[0], b[0]))
two = run(base + ['ccball.contour_amp=14', 'ccball.contour_period=110',
                  'ccball.contour_speed=0.45'], 128, 128, grey*31)
check("contour ripples between frames", not np.array_equal(two[0], two[1]))
# rowtear amount 0 = identity; amount > 0 shifts some rows
grad = np.tile(np.linspace(0, 255, 128, dtype=np.uint8)[None, :, None], (128, 1, 3)).tobytes()
out = run(['--look-stack', 'rowtear', '--look-set', 'rowtear.amount=0'], 128, 128, grad)
check("rowtear amount 0 = identity", np.array_equal(out[0], np.tile(np.linspace(0, 255, 128, dtype=np.uint8)[None, :, None], (128, 1, 3)).astype(np.float32)))
out = run(['--look-stack', 'rowtear', '--look-set', 'rowtear.amount=24', 'rowtear.duty=1.0',
           'rowtear.bursts=6', 'rowtear.band=24'], 128, 128, grad*61)
check("rowtear shifts rows in bursts", not np.array_equal(out[0], out[10]))
# rgbdots: split 0 / strength 0 = identity; strength > 0 varies per cell on grey
out = run(['--look-stack', 'rgbdots', '--look-set', 'rgbdots.split=0', 'rgbdots.strength=0'], 128, 128, grey)
check("rgbdots off = identity", np.array_equal(out[0], np.full((128,128,3), 128.0)))
out = run(['--look-stack', 'rgbdots', '--look-set', 'rgbdots.split=0', 'rgbdots.pitch=8', 'rgbdots.strength=0.8'], 128, 128, grey)
check(f"rgbdots per-dot colour varies (std {out[0].std():.1f} > 10)", out[0].std() > 10)
# scan: intensity 0 = identity; horizontal line at frame 0 brightens top rows
out = run(['--look-stack', 'scan', '--look-set', 'scan.intensity=0'], 128, 128, grey)
check("scan intensity 0 = identity", np.array_equal(out[0], np.full((128,128,3), 128.0)))
out = run(['--look-stack', 'scan', '--look-set', 'scan.speed=0.2', 'scan.thickness=192',
           'scan.intensity=0.5', 'scan.mode=0'], 128, 128, grey*31)
check("scan line brightens top rows at frame 0", out[0, 2, 64, 0] > 128)
check("scan moves between frames", not np.array_equal(out[0], out[15]))
# scan.width is p5 (depth-mode luma band half-width), not p1 (thickness):
# width=1.0 on mid-grey at frame 0 (pos 0) must brighten toward ~192.
out = run(['--look-stack', 'scan', '--look-set', 'scan.speed=0', 'scan.thickness=192',
           'scan.intensity=0.5', 'scan.mode=2', 'scan.width=1.0'], 128, 128, grey)
check(f"scan depth width=1.0 brightens mid-grey ({out[0, 64, 64, 0]:.0f} > 160)", out[0, 64, 64, 0] > 160)
# sparkle prob 0 = identity; prob > 0 flashes some dots brighter
out = run(['--look-stack', 'sparkle', '--look-set', 'sparkle.prob=0'], 128, 128, grey)
check("sparkle prob 0 = identity", np.array_equal(out[0], np.full((128,128,3), 128.0)))
out = run(['--look-stack', 'sparkle', '--look-set', 'sparkle.pitch=8', 'sparkle.prob=0.2', 'sparkle.gain=1.0'], 128, 128, grey)
check(f"sparkle flashes some dots brighter ({(out[0] > 128).mean():.2%} of pixels)", (out[0] > 128).mean() > 0.01)
sys.exit(0 if ok else 1)
EOF
exit $fail
