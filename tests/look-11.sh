#!/bin/bash
# tests/look-11.sh: ccball.body (p27, plan/body-shape.md step 2).
# Height comes from the subject cutout, not brightness; off is
# byte-identical, bad values refused, body does not turn on the matte.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look11.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
    -frames:v 1 -f rawvideo -pix_fmt rgb24 "$T/frame.raw" || exit 1
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -i "$INPUT" \
    -frames:v 10 -f rawvideo -pix_fmt rgb24 "$T/frames.raw" || exit 1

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
        print("FAIL: dotpipe failed:", ' '.join(flags), p.stderr.decode()[:1000]); sys.exit(1)
    return np.frombuffer(p.stdout, np.uint8).reshape(-1, h, w, 3)
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and bool(cond)

W, H = 720, 1280
frame = open(f"{T}/frame.raw", "rb").read()
assert len(frame) == W * H * 3
# Relief on, shading/sway off: plain ccball halftone stack.
base = ['--look-stack', 'ccball', '--look-set', 'ccball.pitch_px=8',
        'ccball.size_min=15', 'ccball.size_max=95',
        'ccball.shading=0', 'ccball.sway_deg=0', 'ccball.sway_period=0',
        'ccball.relief_r=10', 'ccball.relief_amp=150',
        'ccball.displace=0', 'ccball.scatter=0']
check("body=0 = unset, byte for byte (real frame)",
      np.array_equal(run(base, W, H, frame)[0],
                     run(base + ['ccball.body=0'], W, H, frame)[0]))
check("body=1 differs from body=0 (real frame)",
      not np.array_equal(run(base + ['ccball.body=0'], W, H, frame)[0],
                         run(base + ['ccball.body=1'], W, H, frame)[0]))
# Flat grey: no subject, so body height is 0 everywhere and relief is
# flat; that is relief_amp near 0 up to rounding (max diff 1).
grey = np.full((256, 256, 3), 128, np.uint8).tobytes()
near = [t if not t.startswith('ccball.relief_amp=') else 'ccball.relief_amp=0.001'
        for t in base]
diff = np.abs(run(base + ['ccball.body=1'], 256, 256, grey).astype(float)
              - run(near, 256, 256, grey).astype(float))
check(f"body=1 on flat grey ~ relief_amp=0.001 (mean abs diff {diff.mean():.4f} < 1)",
      diff.mean() < 1.0)
# matte.level=0: body must not turn the matte on, dots still drawn.
# PFX-halftone has a matte stage (the bare ccball stack does not).
def matte_off(v):
    return ['--look', 'PFX-halftone', '--look-set', 'matte.level=0', f'ccball.body={v}']
o1 = run(matte_off('1'), W, H, frame)[0]
check("body=1 with matte.level=0 still draws dots",
      float((np.any(o1 > 0, axis=2)).mean()) > 0.01)
check("body=1 with matte.level=0 differs from body=0",
      not np.array_equal(o1, run(matte_off('0'), W, H, frame)[0]))
# --subject any: exits 0, deterministic on the same frame.
def any_body(v):
    return base + ['--subject', 'any', '--look-set', f'ccball.body={v}']
p = raw(any_body('1'), W, H, frame)
check("body=1 --subject any exits 0", p.returncode == 0)
check("body=1 --subject any deterministic on the same frame",
      np.array_equal(run(any_body('1'), W, H, frame),
                     run(any_body('1'), W, H, frame)))
for bad in ('-0.1', '1.1', 'nan'):
    p = raw(base + [f'ccball.body={bad}'], 256, 256, grey)
    check(f"body={bad} refused", p.returncode != 0)
ten = open(f"{T}/frames.raw", "rb").read()
assert len(ten) == 10 * W * H * 3
check("body=1 deterministic over 10 frames",
      np.array_equal(run(base + ['ccball.body=1'], W, H, ten),
                     run(base + ['ccball.body=1'], W, H, ten)))
sys.exit(0 if ok else 1)
EOF
exit $fail
