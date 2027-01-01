#!/bin/bash
# tests/look-15.sh: light trails (stage `trail`, option --look-trails).
# The picture is compared with the same maths in numpy. Made-up frames.
set -u
. "$(dirname "$0")/lib.sh"
build || exit 1
find_python

"$PY" - "$ROOT/dotpipe/dotpipe" <<'EOF'
import subprocess, sys
import numpy as np
BIN = sys.argv[1]
fails = 0
def check(name, good, why=''):
    global fails
    print(('PASS: ' if good else 'FAIL: ') + name + ('' if good else '  [' + str(why)[:200].strip() + ']'))
    fails += not good
def raw(args, f):
    return subprocess.run([BIN, '-w', str(f.shape[2]), '-h', str(f.shape[1]), *args.split()],
                          input=f.tobytes(), capture_output=True, timeout=60)
def run(args, f):
    p = raw(args, f)
    if p.returncode or len(p.stdout) != f.size:
        return None
    return np.frombuffer(p.stdout, np.uint8).reshape(f.shape).astype(int)
def near(a, b, tol=1):
    return a is not None and b is not None and np.abs(a - b).max() <= tol
def far(a, b):
    return 'no picture' if a is None or b is None else np.abs(a - b).max()

def box(a, r, ax):
    n = a.shape[ax]; out = np.zeros_like(a); i = np.arange(n)
    for d in range(-r, r + 1):
        out += np.take(a, np.clip(i + d, 0, n - 1), ax)
    return out / (2 * r + 1)
def model(frames, fps, level=1.0, fade=1.0):
    h, w = frames[0].shape[:2]
    r = int(np.floor(3 * max(1, min(w, h) / 720) + .5))
    keep = 10 ** (-1 / (fade * fps)); S = None; res = []
    for f in frames:
        c = f.astype(float); b = c
        for _ in range(3):
            b = box(box(b, r, 1), r, 0)
        y = b @ np.array([.3, .6, .1]); mx = b.max(-1, keepdims=True)
        hue = np.where(mx > 0, (b / np.maximum(mx, 1e-9)) ** 2, 1)
        new = np.concatenate([c * hue, y[..., None]], -1)
        S = new if S is None else np.maximum(new, S * keep)
        k = np.clip((S[..., 3] - y - 14) * 1.5 / 90, 0, 1) * level
        res.append(np.maximum(c, S[..., :3] * k[..., None]))
    return np.rint(np.array(res)).astype(int)

def movie(w, h, n=12, solid=False):
    """A dotted green and orange block moving over a dim dotted ground."""
    yy, xx = np.mgrid[0:h, 0:w]; dots = ((xx % 4 < 2) & (yy % 4 < 2))[..., None]
    out = np.zeros((n, h, w, 3), np.uint8)
    for i in range(n):
        f = np.where(dots, [20, 60, 15], [0, 8, 0])
        x = 10 + i * 6
        on = ((xx >= x) & (xx < x + 30) & (yy > h // 4) & (yy < h * 3 // 4))[..., None]
        col = np.where((yy < h // 2)[..., None], [160, 255, 130], [255, 150, 40])
        out[i] = np.where(on & (dots | solid), col, f)
    return out
M = movie(160, 120)
ID = '--look-stack identity'
plain = run(ID, M)

for args, kw in (('--fps 24 --look-trails 1', dict(fps=24)), ('--fps 30 --look-trails 0.5', dict(fps=30, level=.5)),
                 ('--fps 24 --look-trails 1 --look-set trail.fade=0.3', dict(fps=24, fade=.3)),
                 ('--fps 60 --look-trails 1 --look-set trail.fade=3', dict(fps=60, fade=3.0))):
    a = run(f'{ID} {args}', M); b = model(M, **kw)
    check(f'same as the numpy model: {args}', near(a, b), far(a, b))
a = run(f'{ID} --look-trails 1', M)
check('the trail is really there', a is not None and (a - plain)[-1].max() > 15, far(a, plain))
check('the picture never gets darker', a is not None and (a - plain).min() >= 0)
check('the first frame has no trail', a is not None and near(a[0], plain[0], 0))
check('two runs are identical', near(a, run(f'{ID} --look-trails 1', M), 0))
S = np.repeat(M[:1], 8, 0)
check('a still video is left alone', near(run(f'{ID} --look-trails 1', S), run(ID, S), 0))
B = movie(1000, 900, 4)
a, b = run(f'{ID} --look-trails 1', B), model(B, 24)
check('large picture: the blur grows with the size', near(a, b), far(a, b))

# the option
check('--look-trails 0 changes nothing', near(run(f'{ID} --look-trails 0', M), plain, 0))
a = run(f'{ID} --look-trails 0.5', M)
check('the option may stand first', near(a, run(f'--look-trails 0.5 {ID}', M), 0))
check('--look-stack with trail is the same as the option', near(run('--look-stack identity,trail --look-set trail.level=0.5', M), a, 0))
x = run(f'{ID} --look-trails 1 --look-anim trail.level=0:0.5', M)
check('trail.level can be animated', near(x, a, 0))
# a trail is the last stage, so it equals the numpy maths on the finished look (made from 8 bits, hence 5)
BR = movie(160, 120, solid=True)
for look in ('PFX-dots-small --look-set matte.level=0', 'PFX-strings-hot', 'PFX-glow-strings', 'T2'):
    p, q = run(f'--look {look}', BR), run(f'--look {look} --look-trails 1', BR)
    check(f'{look}: trails show', p is not None and q is not None and np.abs(p - q).max() > 15, far(p, q))
    m = None if p is None else model(p, 24)
    check(f'{look}: trails only on the finished picture', near(q, m, 5), far(q, m))

# wrong command lines
T = '--look T2 '
for line, word in (('--look-trails 1', '--look-trails'), (T + '--look-trails', '--look-trails'), (T + '--look-trails 1.5', '--look-trails'),
                   (T + '--look-trails -1', '--look-trails'), (T + '--look-trails abc', '--look-trails'), (T + '--look-trails nan', '--look-trails'),
                   (T + '--look-set trail.fade=1', 'no such stage'), (T + '--look-trails 1 --look-set trail.fade=0', 'trail'),
                   (T + '--look-trails 1 --look-set trail.fade=11', 'trail'), (T + '--look-trails 1 --look-set trail.level=2', 'trail'),
                   (T + '--look-trails 1 --look-set trail.keep=1', 'trail'),
                   ('--look-stack trail,trail', 'trail'), ('--look-stack trail --look-trails 1', 'trail')):
    p = raw(line, M); err = p.stderr.decode()
    check(f'refused: {line}', p.returncode == 1 and err.startswith('dotpipe: ') and word in err and not p.stdout, err)
sys.exit(1 if fails else 0)
EOF
