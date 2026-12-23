#!/bin/bash
# tests/look-03.sh: ccball stage. Flat grey -> lattice FFT peak at pitch;
# coverage ~ pi/4*(size/100)^2; Crisp hard edge, Medium soft; displace
# shifts a bright square radially by the camera formula; determinism.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look03.XXXXXX); trap 'rm -rf "$T"' EXIT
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
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and cond

CB = ['--look-stack', 'ccball']

# 1) flat grey, pitch 8: FFT peak period = 8.0 +/- 0.1
out = run(CB + ['--look-set', 'ccball.pitch_px=8', 'ccball.size=50',
                'ccball.shading=0', 'ccball.displace=0'], 256, 256,
          np.full((256, 256, 3), 128, np.uint8).tobytes())
F = np.abs(np.fft.fftshift(np.fft.fft2(out[..., 0] - out[..., 0].mean())))
F[128, 128] = 0  # DC
iy, ix = np.unravel_index(np.argmax(F), F.shape)
fy, fx = (iy - 128) / 256.0, (ix - 128) / 256.0
period = 1.0 / max(abs(fx), abs(fy))
check(f"FFT lattice period {period:.3f} (pitch 8.0 +/- 0.1)",
      abs(period - 8.0) <= 0.1 and (abs(fx) > 0 or abs(fy) > 0))

# 2) coverage: pitch 20, size 50, Crisp, flat grey -> pi/4*0.25 = 0.196
out = run(CB + ['--look-set', 'ccball.pitch_px=20', 'ccball.size=50',
                'ccball.shading=0', 'ccball.displace=0'], 200, 200,
          np.full((200, 200, 3), 128, np.uint8).tobytes())
frac = float((out[..., 0] > 64).mean())
check(f"coverage {frac:.3f} vs pi/4*0.5^2=0.196 (+/-0.05)",
      abs(frac - np.pi / 4 * 0.25) <= 0.05)

# 3) edge hardness at pitch 20 / size 50 (radius 5 px), shading 0
# ball centres at (i+0.5)*20 = 10, 30, ... 90, 110: use y=110
def centre_row(coloring):
    out = run(CB + ['--look-set', 'ccball.pitch_px=20', 'ccball.size=50',
                    'ccball.shading=0', 'ccball.displace=0',
                    f'ccball.coloring={coloring}'], 200, 200,
              np.full((200, 200, 3), 128, np.uint8).tobytes())
    return out[110, :, 0]
crisp = centre_row('crisp')
med = centre_row('medium')
check("crisp row is binary (0 or 128)", set(np.unique(crisp).tolist()) <= {0.0, 128.0})
n_mid = int(((med > 0) & (med < 128)).sum())
check(f"medium row has soft edge ({n_mid} intermediate px)", n_mid >= 2)

# 4) displace shifts bright square radially by camera formula.
# Black frame, white square inset 100 px from the right edge (so
# outward-displaced balls stay in frame); pitch 10, size 90, shading 0.
W, H = 720, 1280
sq = np.zeros((H, W, 3), np.uint8)
sq[600:700, W - 120:W - 100] = 255
def centroid(flags):
    out = run(CB + flags, W, H, sq.tobytes())
    ys, xs = np.nonzero(out[..., 0] > 127)
    return float(xs.mean()) if len(xs) else float('nan'), len(xs)
def expected(displace):
    # simulate: white balls are cells whose centre is in the square;
    # projected centres c + (p-c)*zoom/(zoom-z), zoom scaled by W/1920
    zoom = 2666.7 * W / 1920.0
    cx, cy = (W - 1) * 0.5, (H - 1) * 0.5
    xs, ys = [], []
    for cj in range(H // 10):
        for ci in range(W // 10):
            px, py = (ci + 0.5) * 10.0, (cj + 0.5) * 10.0
            if 600 <= py < 700 and W - 120 <= px < W - 100:
                f = zoom / (zoom - displace)  # brightness 1.0
                xs.append(cx + (px - cx) * f); ys.append(cy + (py - cy) * f)
    return float(np.mean(xs))
base_x, _ = centroid(['--look-set', 'ccball.pitch_px=10', 'ccball.size=90',
                      'ccball.shading=0', 'ccball.displace=0'])
disp_x, _ = centroid(['--look-set', 'ccball.pitch_px=10', 'ccball.size=90',
                      'ccball.shading=0', 'ccball.displace=100'])
shift_meas = disp_x - base_x
shift_exp = expected(100) - expected(0)
check(f"displace radial shift {shift_meas:.2f} px vs formula {shift_exp:.2f} (+/-0.5)",
      abs(shift_meas - shift_exp) <= 0.5)

# 5) determinism (with scatter on)
a = run(CB + ['--look-set', 'ccball.pitch_px=3.6', 'ccball.size=29',
              'ccball.shading=-100', 'ccball.displace=58',
              'ccball.property=brightness', 'ccball.scatter=2'], 256, 256,
        np.full((256, 256, 3), 128, np.uint8).tobytes())
b = run(CB + ['--look-set', 'ccball.pitch_px=3.6', 'ccball.size=29',
              'ccball.shading=-100', 'ccball.displace=58',
              'ccball.property=brightness', 'ccball.scatter=2'], 256, 256,
        np.full((256, 256, 3), 128, np.uint8).tobytes())
check("determinism (scatter 2)", np.array_equal(a, b))
sys.exit(0 if ok else 1)
EOF
exit $fail
