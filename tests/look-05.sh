#!/bin/bash
# tests/look-05.sh: radialblur, composite, hueshift, bands stages.
# Flat/gradient fixtures: identity at off values, centre fixed under
# radialblur, composite opacity/mode, hue rotation, band rows only.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look05.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python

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
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and cond

grey = np.full((128, 128, 3), 128, np.uint8).tobytes()
# radialblur amount 0 = identity; centre pixel fixed under blur
out = run(['--look-stack', 'radialblur', '--look-set', 'radialblur.amount=0'], 128, 128, grey)
check("radialblur amount 0 = identity", np.array_equal(out, np.full((128,128,3), 128.0)))
# bright square just inside the centre: inward samples bleed it outward
sq = np.zeros((720, 720, 3), np.uint8); sq[:, 370:390] = 255
out = run(['--look-stack', 'radialblur', '--look-set', 'radialblur.amount=30'], 720, 720, sq.tobytes())
check(f"radialblur bleeds inner square outward (x=400 {out[360,400,0]:.0f} > 20)", out[360, 400, 0] > 20)
check("radialblur square itself stays bright", out[360, 380, 0] > 100)
# composite opacity 0 = original frame (exposure stage in front of it)
out = run(['--look-stack', 'exposure,composite',
           '--look-set', 'exposure.exposure=2.0',
           '--look-set', 'composite.opacity=0'], 128, 128, grey)
check("composite opacity 0 = original grey 128", np.all(out == 128))
# composite Normal opacity 0.5 = midpoint of original and exposed
out = run(['--look-stack', 'exposure,composite',
           '--look-set', 'exposure.exposure=2.0',
           '--look-set', 'composite.opacity=0.5', 'composite.mode=normal'], 128, 128, grey)
check(f"composite Normal 0.5 = {out[64,64,0]:.0f} (expect ~192)", abs(out[64,64,0] - 192) <= 2)
# composite Add opacity 1 = original + exposed, clipped
out = run(['--look-stack', 'exposure,composite',
           '--look-set', 'exposure.exposure=2.0',
           '--look-set', 'composite.opacity=1.0', 'composite.mode=add'], 128, 128, grey)
check("composite Add 1.0 clips to 255", out[64, 64, 0] == 255)
# hueshift 0 = identity; +120 rotates red -> green
out = run(['--look-stack', 'hueshift', '--look-set', 'hueshift.angle=0'], 128, 128, grey)
check("hueshift 0 = identity", np.array_equal(out, np.full((128,128,3), 128.0)))
red = np.zeros((128, 128, 3), np.uint8); red[:] = (255, 0, 0)
out = run(['--look-stack', 'hueshift', '--look-set', 'hueshift.angle=120'], 128, 128, red.tobytes())
check(f"hueshift +120 red -> green (G {out[64,64,1]:.0f}, R {out[64,64,0]:.0f})",
      out[64, 64, 1] > 200 and out[64, 64, 0] < 60)
# bands: period is @1920 (shader scales p0 by w/1920), and the phase is
# warped by noise, so bands are not straight rows. Use a 1920-wide frame
# so period=128 is a real 128 px period. Default mode (p4=0) is add.
out = run(['--look-stack', 'bands', '--look-set', 'bands.period=128', 'bands.width=0.25',
           'bands.speed=0', 'bands.gain=0'], 1920, 1080, np.full((1080, 1920, 3), 128, np.uint8).tobytes())
check("bands gain 0 = identity", np.array_equal(out, np.full((1080,1920,3), 128.0)))
out = run(['--look-stack', 'bands', '--look-set', 'bands.period=128', 'bands.width=0.25',
           'bands.speed=0', 'bands.gain=1.0'], 1920, 1080, np.full((1080, 1920, 3), 128, np.uint8).tobytes())
check(f"bands brighten some pixels ({100*np.mean(out > 128):.1f}% > 128)", np.mean(out > 128) > 0.05)
check(f"bands leave a clear share untouched ({100*np.mean(out == 128):.1f}% == 128)", np.mean(out == 128) > 0.50)
check(f"bands never darken ({100*np.mean(out < 128):.1f}% < 128)", np.all(out >= 128))
# bands.mode sets only p[4] (0 add, 1 multiply); it must not clobber p[1] (width)
# or p[4] (which would make width=0.25 look like width=1.0: ~95% brighter).
base = ['--look-stack', 'bands', '--look-set', 'bands.period=128', 'bands.width=0.25',
        'bands.speed=0', 'bands.gain=1.0']
wide = np.full((1080, 1920, 3), 128, np.uint8).tobytes()
for mode in ('add', 'multiply'):
    out = run(base + ['--look-set', f'bands.mode={mode}'], 1920, 1080, wide)
    check(f"bands mode={mode} keeps width=0.25 ({100*np.mean(out > 128):.1f}% brighter, want 10-40%)",
          0.10 < np.mean(out > 128) < 0.40)
    check(f"bands mode={mode} never darkens", np.all(out >= 128))
check("bands mode=add == mode=0", np.array_equal(
    run(base + ['--look-set', 'bands.mode=add'], 1920, 1080, wide),
    run(base + ['--look-set', 'bands.mode=0'], 1920, 1080, wide)))
check("bands mode=multiply == mode=1", np.array_equal(
    run(base + ['--look-set', 'bands.mode=multiply'], 1920, 1080, wide),
    run(base + ['--look-set', 'bands.mode=1'], 1920, 1080, wide)))
bad = subprocess.run([BIN, '-w', '128', '-h', '128', '--fps', '30', '--look-stack', 'bands',
                      '--look-set', 'bands.mode=sideways'], input=np.zeros(128*128*3, np.uint8).tobytes(),
                     capture_output=True)
check("bands mode=sideways rejected", bad.returncode != 0)
sys.exit(0 if ok else 1)
EOF
exit $fail
