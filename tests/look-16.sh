#!/bin/bash
# tests/look-16.sh: colours (stage `color`, option --look-color).
# Each pixel keeps its brightness (largest channel) and its strength of
# colour; only the hue is set. Compared with the same maths in numpy.
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
find_python

"$PY" - "$ROOT/dotpipe/dotpipe" <<'EOF'
import subprocess, sys
import numpy as np
BIN = sys.argv[1]
W, H = 160, 120
fails = 0
def check(name, good, why=''):
    global fails
    print(('PASS: ' if good else 'FAIL: ') + name + ('' if good else '  [' + str(why)[:200].strip() + ']'))
    fails += not good
def raw(args, f=None):
    f = F if f is None else f
    return subprocess.run([BIN, '-w', str(W), '-h', str(H), *args.split()], input=f.tobytes(), capture_output=True, timeout=60)
def run(args, f=None):
    f = F if f is None else f
    p = raw(args, f)
    if p.returncode or len(p.stdout) != f.size:
        return None
    return np.frombuffer(p.stdout, np.uint8).reshape(f.shape).astype(int)
def near(a, b, tol=1):
    return a is not None and b is not None and np.abs(a - b).max() <= tol
def far(a, b):
    return 'no picture' if a is None or b is None else np.abs(a - b).max()
def model(a, hue, sat=1.0):
    a = a.astype(float); mx = a.max(-1); d = (mx - a.min(-1)) * sat
    def ch(n):
        k = (n + hue / 60) % 6
        return mx - d * np.clip(np.minimum(k, 4 - k), 0, 1)
    return np.rint(np.stack([ch(5), ch(3), ch(1)], -1)).astype(int)

rng = np.random.default_rng(7)
F = rng.integers(0, 256, (3, H, W, 3), dtype=np.uint8)
F[0, :20] = 0; F[0, 20:40] = 255; F[0, 40:60] = (90, 255, 60); F[0, 60:80] = 128
ID = '--look-stack identity'
NAMES = dict(red=0, amber=38, green=115, cyan=185, blue=215, purple=275, pink=325)
for name, hue in NAMES.items():
    a, b = run(f'{ID} --look-color {name}'), model(F, hue)
    check(f'{name}: same as the numpy model', near(a, b), far(a, b))
for name in ('grey', 'gray', 'bw'):
    a = run(f'{ID} --look-color {name}'); b = np.repeat(F.max(-1, keepdims=True), 3, -1).astype(int)
    check(f'{name}: all three channels the same, as bright as before', near(a, b), far(a, b))
for v in ('0', '360', '60', '200.5'):
    a, b = run(f'{ID} --look-color {v}'), model(F, float(v))
    check(f'{v} degrees: same as the numpy model', near(a, b), far(a, b))
plain = run(ID); blue = run(f'{ID} --look-color blue')
check('without the option nothing changes', near(plain, F.astype(int), 0))
check('the option may stand first', near(run(f'--look-color blue {ID}'), blue, 0))
check('the same with --look-stack', near(run('--look-stack identity,color --look-set color.hue=215'), blue, 0))
a = run(f'{ID} --look-color blue --look-set color.sat=0.5')
check('color.sat makes it paler', near(a, model(F, 215, .5)), far(a, model(F, 215, .5)))
a = run(f'{ID} --look-color blue --look-anim color.hue=0:0')
check('color.hue can be animated', near(a, model(F, 0)))

# real looks: the finished picture in another colour, also behind and with trails
M = np.zeros((6, H, W, 3), np.uint8) + np.uint8(25)
for i in range(6):
    M[i, 30:90, 10 + 9 * i:45 + 9 * i] = (230, 190, 170)
for look in ('PFX-dots-small --look-set matte.level=0', 'PFX-lines-fine', 'PFX-strings-hot', 'PFX-glow-strings', 'PFX-red',
             'PFX-lines-fine --look-trails 1', 'PFX-glow-strings --look-trails 1'):
    p = run(f'--look {look}', M)
    for name, hue, sat in (('blue', 215, 1), ('grey', 0, 0)):
        q = run(f'--look {look} --look-color {name}', M)
        m = None if p is None else model(p, hue, sat)
        check(f'{look}: {name}', near(q, m, 2) and p.max() > 30, far(q, m))

T = '--look T2 '
for line, word in (('--look-color blue', '--look-color'), (T + '--look-color', '--look-color'), (T + '--look-color teal', '--look-color'),
                   (T + '--look-color Blue', '--look-color'), (T + '--look-color -1', '--look-color'), (T + '--look-color 361', '--look-color'),
                   (T + '--look-color nan', '--look-color'), (T + '--look-color 20x', '--look-color'),
                   (T + '--look-color blue --look-set color.hue=400', 'color'), (T + '--look-color blue --look-set color.sat=2', 'color'),
                   (T + '--look-color blue --look-set color.sat=-1', 'color')):
    p = raw(line); err = p.stderr.decode()
    check(f'refused: {line}', p.returncode == 1 and err.startswith('dotpipe: ') and word in err and not p.stdout, err)
p = raw(T + '--look-color teal').stderr.decode()
check('the message lists the names', all(n in p for n in (*NAMES, 'grey')), p)
sys.exit(1 if fails else 0)
EOF
