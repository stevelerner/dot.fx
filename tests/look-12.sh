#!/bin/bash
# tests/look-12.sh: the `dashes` stage (stage 21). Error-diffusion dashes:
# brightness carried along each row of cells, a dash when the total reaches
# 1/2. Flat grey 64 at carry=1 gives about 0.0627 lit pixels, rows repeat
# every cell_h, wave_amp bends the strings and wave_speed moves them.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look12.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python

"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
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
        print("FAIL: dotpipe failed:", ' '.join(flags), p.stderr.decode()[:1500]); sys.exit(1)
    return np.frombuffer(p.stdout, np.uint8).reshape(-1, h, w, 3).astype(np.float32)
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and bool(cond)

W, H = 720, 64
BASE = {'cell_w': 4, 'cell_h': 4, 'dash_h': 1, 'wave_amp': 0}
def stack(d, **over):
    return ['--look-stack', 'dashes', '--look-set'] + [f'dashes.{k}={v}' for k, v in {**d, **over}.items()]
def flat(grey, w=W, h=H):
    return np.tile(np.array([grey] * 3, np.uint8), (h, w, 1)).tobytes()
def one(flags, grey, w=W, h=H):
    return run(flags, w, h, flat(grey, w, h))[0]
def lit_share(out):
    return float((out > 127).mean())

# 1) flat grey 64, carry=1
s64 = lit_share(one(stack(BASE, carry=1), 64))
check(f"grey 64 carry=1: lit share {s64:.4f}, want 0.0627 (within 10%)",
      abs(s64 - 0.0627) <= 0.10 * 0.0627)

# 2) same input: groups of 4 rows repeat the first, only the first row lit
out = one(stack(BASE, carry=1), 64)
groups = out.reshape(-1, 4, W, 3)
check("grey 64 carry=1: every group of 4 rows identical to the first",
      all(np.array_equal(g, groups[0]) for g in groups))
check("grey 64 carry=1: only the first row of each group has lit pixels",
      all(not (g[1:] > 127).any() for g in groups))

# 3) grey 128: about twice as many lit pixels as grey 64
s128 = lit_share(one(stack(BASE, carry=1), 128))
check(f"grey 128 carry=1: lit share {s128:.4f}, want about twice {s64:.4f} (within 10%)",
      abs(s128 - 2 * s64) <= 0.10 * 2 * s64)

# 4) flat grey 8, carry=0.9: no lit pixels
check("grey 8 carry=0.9: no lit pixels", not (one(stack(BASE, carry=0.9), 8) > 127).any())

# 5) grey 64, carry=1 wave_amp=8: groups differ, share still about 0.0627
out = one(stack(BASE, carry=1, wave_amp=8), 64)
groups = out.reshape(-1, 4, W, 3)
s = lit_share(out)
check("grey 64 wave_amp=8: groups are no longer all identical",
      not all(np.array_equal(g, groups[0]) for g in groups))
check(f"grey 64 wave_amp=8: lit share {s:.4f}, want 0.0627 (within 10%)",
      abs(s - 0.0627) <= 0.10 * 0.0627)

# 6) wave_speed 0: two equal frames give equal outputs; wave_speed 1: different
data2 = flat(64) * 2
a = run(stack(BASE, carry=1, wave_amp=8, wave_speed=0), W, H, data2)
check("wave_amp=8 wave_speed=0: two equal frames give equal outputs", np.array_equal(a[0], a[1]))
b = run(stack(BASE, carry=1, wave_amp=8, wave_speed=1), W, H, data2)
check("wave_amp=8 wave_speed=1: two equal frames give different outputs", not np.array_equal(b[0], b[1]))

# 7) odd size 721x65, wave_amp=8: exit 0, right number of bytes
out = run(stack(BASE, carry=1, wave_amp=8), 721, 65, flat(64, 721, 65))
check("721x65 wave_amp=8: right number of bytes", out.shape == (1, 65, 721, 3))

# 8) refused, message starting "--look-set: dashes"
for bad in ('carry=-0.1', 'carry=1.1', 'carry=nan', 'cell_w=0', 'cell_h=0',
            'dash_h=5', 'wave_amp=-1', 'wave_period=0', 'wave_speed=nan'):
    key, val = bad.split('=')
    over = {key: val}
    if key == 'dash_h':
        over['cell_h'] = 4
    p = raw(stack(BASE, **over), W, H, flat(64))
    check(f"refused: {bad}",
          p.returncode != 0 and p.stderr.startswith(b'dotpipe: --look-set: dashes'))

# 9) the PFX-strings preset on 10 frames of model.mp4
fr = open(T + '/frames.raw', 'rb').read()
a = run(['--look', 'PFX-strings'], 720, 1280, fr)
b = run(['--look', 'PFX-strings'], 720, 1280, fr)
check("PFX-strings: two runs identical", np.array_equal(a, b))
check("PFX-strings: output not all black", a.max() > 127)
sys.exit(0 if ok else 1)
EOF
exit $fail
