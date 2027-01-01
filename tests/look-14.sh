#!/bin/bash
# tests/look-14.sh: automatic brightness before a look. On by default with
# --look, off by default with --look-stack; --look-auto on|off decides.
# Dark video (mid up to 0.18) is left alone, from 0.30 it works fully.
# The brightness of a frame is measured as lo/mid/hi (2%, 50%, 98% of the
# pixels are at or below) and the look gets an exposure stage in front with
# the matching values. Small made-up frames, no video.
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
find_python

"$PY" - "$ROOT/dotpipe/dotpipe" <<'EOF'
import math, subprocess, sys
import numpy as np
BIN = sys.argv[1]
W, H = 192, 128
fails = 0
def check(name, good, why=''):
    global fails
    print(('PASS: ' if good else 'FAIL: ') + name + ('' if good else '  [' + str(why)[:200] + ']'))
    fails += not good
def raw(args, data):
    return subprocess.run([BIN, '-w', str(W), '-h', str(H), *args.split()], input=data, capture_output=True, timeout=60)
def run(args, data):
    p = raw(args, data)
    if p.returncode or len(p.stdout) != len(data):
        return None
    return np.frombuffer(p.stdout, np.uint8).reshape(-1, H, W, 3).astype(int)
def frame(lo, hi, power=1.0, tint=(1, 1, 1)):
    x = np.linspace(0, 1, W * H).reshape(H, W) ** power
    f = (lo + (hi - lo) * x)[..., None] * np.array(tint)
    return np.clip(np.rint(f), 0, 255).astype(np.uint8)
def measure(f):
    f = f.astype(int)
    y = np.sort(((54 * f[..., 0] + 183 * f[..., 1] + 19 * f[..., 2]) >> 8).ravel())
    return [y[int(y.size * q)] / 255 for q in (.02, .5, .98)]
def values(lo, mid, hi):
    span = max(hi - lo, 0.25)
    m = min(max((mid - lo) / span, .02), .98)
    g = min(max(math.log(.2) / math.log(m), 1.0), 3.0)
    t = min(max((mid - .18) / .12, 0), 1)
    return t * math.log2(1 / span), -t * lo / span, 1 + (1 / g - 1) * t
def by_hand(f, stack='exposure'):
    e, o, g = values(*measure(f))
    return (f'--look-stack exposure,{stack} --look-set exposure#1.exposure={e:.6f} '
            f'exposure#1.offset={o:.6f} exposure#1.gamma={g:.6f}')
def near(a, b, tol=1):
    return a is not None and b is not None and np.abs(a - b).max() <= tol

cases = {'bright': frame(20, 250, .4), 'dark': frame(0, 90, 2), 'middle': frame(20, 230), 'a bit dark': frame(5, 150, 1.5),
         'coloured': frame(30, 240, .5, (1, .6, .3)), 'hazy': frame(120, 200),
         'almost flat': frame(100, 110), 'white': frame(255, 255), 'black': frame(0, 0)}
for name, f in cases.items():
    a, b = run('--look-stack exposure --look-auto on', f.tobytes()), run(by_hand(f), f.tobytes())
    check(f'{name}: same as the exposure stage set by hand', near(a, b),
          'no picture' if a is None or b is None else np.abs(a - b).max())
b = cases['bright']
off, on = run('--look-stack exposure', b.tobytes()), run('--look-stack exposure --look-auto on', b.tobytes())
check('a bright frame gets darker', on is not None and on.mean() < off.mean() - 20)
# the setting works wherever it stands, and --look-set still means the look's own stages
x, y = run('--look-auto on --look-stack exposure', b.tobytes()), on
check('the place of the option does not matter', near(x, y, 0))
e = run('--look-stack exposure --look-auto on --look-set exposure.exposure=-1', b.tobytes())
g = run(by_hand(b) + ' exposure#2.exposure=-1', b.tobytes())
check("--look-set changes the look's own exposure stage", near(e, g) and not near(e, on))
e = run('--look-stack exposure --look-auto on --look-anim exposure.exposure=0:-1', b.tobytes())
check("--look-anim changes the look's own exposure stage", near(e, g))
# real looks, also with a second look behind
for look in ('T2', 'PFX-dots-small', 'PFX-glow-strings'):
    p, q = run(f'--look {look} --look-auto off', b.tobytes()), run(f'--look {look}', b.tobytes())
    q2 = run(f'--look {look} --look-auto on', b.tobytes())
    check(f'{look}: on by default, off gives another picture',
          p is not None and q is not None and not near(p, q) and near(q, q2, 0))
    dk = cases['dark'].tobytes()
    check(f'{look}: dark video is left alone, byte for byte', near(run(f'--look {look} --look-auto off', dk), run(f'--look {look}', dk), 0))
check('--look-stack: off by default', near(off, run('--look-stack exposure --look-auto off', b.tobytes()), 0) and not near(off, on))
far = run('--look PFX-glow-strings --look-set behind.halo=0', b.tobytes())
fa0 = run('--look PFX-glow-strings --look-auto off --look-set behind.halo=0', b.tobytes())
check('PFX-glow-strings: the scene behind changes too', far is not None and not near(far[:, :16, :16], fa0[:, :16, :16]))
# over time: starts at the first frame's own values, then eases, no jump
d = cases['dark']
N = 60
steady = run('--fps 24 --look-stack exposure --look-auto on', b.tobytes() * 5)
check('a still video does not change', steady is not None and np.abs(steady - steady[0]).max() == 0)
fps = 24
cut = run(f'--fps {fps} --look-stack exposure --look-auto on', d.tobytes() + b.tobytes() * N)
if cut is None:
    check('after a cut: eases over 2 seconds', False, 'no picture')
else:
    cur = measure(d); k = 1 - math.exp(-1 / (2 * fps)); worst = 0
    new = measure(b)
    for i in range(1, N + 1):
        cur = [c + (n - c) * k for c, n in zip(cur, new)]
        if i in (1, 2, 12, 24, 60):
            ex, of, ga = values(*cur)
            one = run(f'--look-stack exposure --look-set exposure.exposure={ex:.6f} exposure.offset={of:.6f} exposure.gamma={ga:.6f}', b.tobytes())
            worst = max(worst, np.abs(one[0] - cut[i]).max())
    check('after a cut: eases over 2 seconds', worst <= 1, worst)
# wrong command lines
for line, why in (('--look-auto on', 'no look'), ('--look-auto off --vignette 0.5', 'no look'), ('--look T2 --look-auto', 'no value'), ('--look T2 --look-auto 1', 'bad value'), ('--look T2 --look-auto --subject any', 'no value')):
    p = raw(line, b.tobytes()); err = p.stderr.decode()
    check(f'refused: {line} ({why})', p.returncode == 1 and err.startswith('dotpipe: ') and not p.stdout, err)
    check(f'message names --look-auto: {line}', '--look-auto' in err, err)
sys.exit(1 if fails else 0)
EOF
