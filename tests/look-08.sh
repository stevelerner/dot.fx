#!/bin/bash
# tests/look-08.sh: ccball halftone (p20 size_min, p21 size_max, p22
# size_gamma, p23 ink_floor, p24 cell_avg) and the PFX-halftone preset.
# Dot radius follows tone, edges are antialiased, bad values are refused,
# and the preset equals PFX-matrix-dots plus its documented overrides.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look08.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
    -frames:v 1 -f rawvideo -pix_fmt rgb24 "$T/frame.raw" || exit 1

"$PY" - "$ROOT/dotpipe/dotpipe" "$T" <<'EOF' || fail=1
import subprocess, sys
import numpy as np
BIN, T = sys.argv[1], sys.argv[2]
def raw(flags, w, h, data):
    return subprocess.run([BIN, '-w', str(w), '-h', str(h), '--fps', '30', *flags],
                          input=data, capture_output=True)
def run(flags, w, h, data):
    p = raw(flags, w, h, data)
    if p.returncode != 0 or len(p.stdout) != len(data):
        print("FAIL: dotpipe failed:", ' '.join(flags), p.stderr.decode()[:1500]); sys.exit(1)
    return np.frombuffer(p.stdout, np.uint8).reshape(-1, h, w, 3).astype(np.float32)
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and bool(cond)

N, PITCH, SMIN, SMAX = 256, 16, 10.0, 90.0
BASE = {'pitch_px': PITCH, 'shading': 0, 'displace': 0}
HT = {**BASE, 'size_min': SMIN, 'size_max': SMAX, 'size_gamma': 0.5, 'ink_floor': 0.55, 'cell_avg': 1}
def stack(d, **over):
    return ['--look-stack', 'ccball', '--look-set'] + [f'ccball.{k}={v}' for k, v in {**d, **over}.items()]
def flat(*rgb):
    c = rgb if len(rgb) == 3 else rgb * 3
    return np.tile(np.array(c, np.uint8), (N, N, 1)).tobytes()
def ball(flags, data): return run(flags, N, N, data)[0]
def radius(t, g=0.5): return PITCH / 2 * (SMIN + (SMAX - SMIN) * t ** g) / 100
def ink(t, f=0.55): return 255 * (f + (1 - f) * t)

# 1) off = the existing look
a = ball(stack(BASE, size=60), flat(140))
b = ball(stack(BASE, size=60, size_min=20, size_max=0, ink_floor=0.2), flat(140))
check("size_max 0 leaves the existing dots unchanged", np.array_equal(a, b))

# 2) radius and brightness follow tone
last = 0
for g in (40, 100, 180, 250):
    t = g / 255
    out = ball(stack(HT), flat(g))[..., 0]
    area = out.sum() / ink(t) / (N / PITCH) ** 2
    want = np.pi * radius(t) ** 2
    check(f"grey {g}: dot area {area:.1f} px, want {want:.1f} (within 6%)", abs(area - want) <= 0.06 * want)
    check(f"grey {g}: brightest pixel {out.max():.0f}, want {ink(t):.0f} (+/-2)", abs(out.max() - ink(t)) <= 2)
    check(f"grey {g}: dots larger than at the darker grey", area > last); last = area
t = 100 / 255
area = ball(stack(HT, size_gamma=1), flat(100))[..., 0].sum() / ink(t) / (N / PITCH) ** 2
want = np.pi * radius(t, 1) ** 2
check(f"size_gamma 1: dot area {area:.1f}, want {want:.1f} (within 6%)", abs(area - want) <= 0.06 * want)
check("black input gives a black frame", ball(stack(HT), flat(0)).max() == 0)

# 3) antialiased edge
out = ball(stack(HT), flat(180))[..., 0]
mid = ((out > 0.05 * out.max()) & (out < 0.95 * out.max())).sum() / (N / PITCH) ** 2
check(f"smooth dot edge ({mid:.0f} in-between pixels per dot, want >= 12)", mid >= 12)

# 4) cell average: a one-pixel speck on the cell centre
sp = np.full((N, N, 3), 60, np.uint8); sp[136, 136] = 255
def speck(avg):
    f = stack(HT, cell_avg=avg)
    d = ball(f, sp.tobytes())[128:144, 128:144, 0].sum()
    return d / ball(f, flat(60))[128:144, 128:144, 0].sum()
s1, s0 = speck(1), speck(0)
check(f"cell_avg 1 mostly ignores a speck (x{s1:.2f}, want < 1.5)", s1 < 1.5)
check(f"cell_avg 0 follows the centre pixel (x{s0:.2f}, want > 2)", s0 > 2)

# 5) key removes dark dots and shrinks the ones in the ramp
k = dict(key_lo=0.2, key_hi=0.6)
check("key: tone below key_lo draws nothing", ball(stack(HT, **k), flat(40)).max() == 0)
lum = 100 / 255; u = (lum - 0.2) / 0.4; t = lum * u * u * (3 - 2 * u)
area = ball(stack(HT, **k), flat(100))[..., 0].sum() / ink(t) / (N / PITCH) ** 2
want = np.pi * radius(t) ** 2
check(f"key: ramp tone shrinks the dot (area {area:.1f}, want {want:.1f} within 8%)", abs(area - want) <= 0.08 * want)

# 6) colour keeps its ratios
c = ball(stack(HT), flat(120, 100, 60)); px = c.reshape(-1, 3)[c[..., 0].argmax()]
check(f"colour ratios kept {px.tolist()} (want 120:100:60)",
      abs(px[1] / px[0] - 100 / 120) < 0.02 and abs(px[2] / px[0] - 0.5) < 0.02)

# 7) shimmer changes brightness, not size
s = ball(stack(HT, shimmer=0.4), flat(180))[..., 0]
check("shimmer changes brightness", np.abs(s - out).max() > 10)
check("shimmer keeps dot size", np.mean((s > 0) != (out > 0)) < 0.01)

# 8) relief + sway: dots still sized by tone, none lost
r = dict(relief_r=10, relief_amp=150, sway_deg=6, sway_period=4)
def cover(g):
    o = ball(stack(HT, **r), flat(g))[..., 0]; return o[32:-32, 32:-32].sum() / ink(g / 255) / 192 ** 2
c1, c2 = cover(60), cover(220)
def expect(g):  # depth z spreads the lattice by f but does not enlarge the dots
    zoom = 2666.7 * N / 1920; f = zoom / (zoom - 150 * g / 255)
    return np.pi * radius(g / 255) ** 2 / (PITCH * f) ** 2
e1, e2 = expect(60), expect(220)
check(f"relief + sway keeps every dot (cover {c1:.3f} want {e1:.3f}, {c2:.3f} want {e2:.3f}; within 10%)",
      abs(c1 / e1 - 1) < 0.1 and abs(c2 / e2 - 1) < 0.1)

# 9) deterministic, scatter on
f = stack(HT, scatter=4, **r); g = np.random.default_rng(1).integers(0, 256, (N, N, 3), np.uint8).tobytes()
check("two runs are identical", np.array_equal(ball(f, g), ball(f, g)))

# 10) bad values are refused
for bad in ('size_max=101', 'size_max=-1', 'size_max=nan', 'size_min=95', 'size_min=-1', 'size_min=nan',
            'size_gamma=0', 'size_gamma=-1', 'size_gamma=nan', 'size_gamma=inf',
            'ink_floor=1.5', 'ink_floor=-0.1', 'ink_floor=nan', 'cell_avg=0.5', 'cell_avg=2', 'cell_avg=nan'):
    key, val = bad.split('=')
    p = raw(stack(HT, **{key: val}), N, N, flat(100))
    check(f"refused: {bad}", p.returncode > 0 and b'ccball.' + key.encode() in p.stderr.replace(b'ccball ', b'ccball.'))

# 10b) more dots than the cell buffers hold: a clear error, not a GPU fault
for over in ({'pitch_px': 1, 'rows': 0.1}, {'pitch_px': 4, 'rows': 0.1, 'detail': 1}):
    p = raw(stack(HT, **over), N, N, flat(100))
    check(f"refused: too many dots {over}", p.returncode > 0 and b'dots too small' in p.stderr)

# 11) p20..p24 work by number, in --look-set and --look-anim
num = {**BASE, 'p20': SMIN, 'p21': SMAX, 'p22': 0.5, 'p23': 0.55, 'p24': 1}
check("p20..p24 equal the named keys", np.array_equal(ball(stack(num), flat(100)), ball(stack(HT), flat(100))))
an = run(stack(HT) + ['--look-anim', 'ccball.p21=0:30,4:90'], N, N, flat(180) * 5)
check("--look-anim ccball.p21 grows the dots", an[4].sum() > 2 * an[0].sum())

# 12) the preset
fr = open(T + '/frame.raw', 'rb').read()
sets = ['matte.level=0', 'ccball.size_min=15', 'ccball.size_max=95', 'ccball.size_gamma=0.5',
        'ccball.ink_floor=0.55', 'ccball.cell_avg=1', 'qca.scale=100.3']
a = run(['--look', 'PFX-halftone', '--look-set', 'matte.level=0'], 720, 1280, fr)
b = run(['--look', 'PFX-matrix-dots', '--look-set', *sets], 720, 1280, fr)
check("PFX-halftone = PFX-matrix-dots + its overrides", np.array_equal(a, b))
m = run(['--look', 'PFX-halftone'], 720, 1280, fr)
check("PFX-halftone has the matte stage", not np.array_equal(a, m))
sys.exit(0 if ok else 1)
EOF
exit $fail
