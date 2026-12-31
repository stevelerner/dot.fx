#!/bin/bash
# tests/look-13.sh: the `behind` stage (stage 22) and PFX-glow-strings.
# PFX-glow-strings is PFX-dots-small with a behind stage last, composited
# over PFX-strings rendered on a copy of the same frame. With
# behind.level=0 behind.halo=0 the background corner is black; each of
# the seven settings changes the picture by name and by pN alike.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look13.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python

"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
    -frames:v 3 -f rawvideo -pix_fmt rgb24 "$T/frames.raw" || exit 1
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
    -frames:v 1 -f rawvideo -pix_fmt rgb24 "$T/frame.raw" || exit 1

"$PY" - "$ROOT/dotpipe/dotpipe" "$T" "$ROOT" <<'EOF' || fail=1
import hashlib, subprocess, sys
import numpy as np
BIN, T, ROOT = sys.argv[1], sys.argv[2], sys.argv[3]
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

W, H = 720, 1280
fr = open(T + '/frames.raw', 'rb').read()
check("PFX-glow-strings: right number of bytes", len(fr) == 3 * W * H * 3)

# 1) PFX-glow-strings: two runs identical
a = run(['--look', 'PFX-glow-strings'], W, H, fr)
b = run(['--look', 'PFX-glow-strings'], W, H, fr)
check("PFX-glow-strings: two runs identical", np.array_equal(a, b))

# 2) every behind setting changes the picture by name, and pN matches
for name, val, p in [('gain', '3', 'p0'), ('level', '2', 'p1'), ('halo', '4', 'p2'),
                     ('halo_r', '200', 'p3'), ('inside', '0', 'p4'),
                     ('mask_lo', '0', 'p5'), ('mask_hi', '1', 'p6')]:
    changed = run(['--look', 'PFX-glow-strings', '--look-set', f'behind.{name}={val}'], W, H, fr)
    check(f"behind.{name}={val} changes the picture", not np.array_equal(changed, a))
    bynum = run(['--look', 'PFX-glow-strings', '--look-set', f'behind.{p}={val}'], W, H, fr)
    check(f"behind.{p}={val} gives the same bytes as behind.{name}={val}",
          np.array_equal(changed, bynum))

# 3) level=0 halo=0: top left 40x40 of the 1.5 s frame black; preset does not
zeroed = run(['--look', 'PFX-glow-strings', '--look-set', 'behind.level=0', 'behind.halo=0'], W, H, fr)
check("behind.level=0 behind.halo=0: top left 40x40 all zero",
      zeroed[0, :40, :40, :].max() == 0)
check("unchanged preset: top left 40x40 not all zero",
      a[0, :40, :40, :].max() > 0)

# 4) refused, non-zero exit, setting name on stderr
for bad in ('gain=nan', 'gain=-1', 'level=3', 'halo=5', 'halo_r=201',
            'inside=1.5', 'mask_lo=0.9', 'mask_hi=1.1'):
    key = bad.split('=')[0]
    p = raw(['--look', 'PFX-glow-strings', '--look-set', f'behind.{bad}'], W, H, fr)
    check(f"refused: behind.{bad}",
          p.returncode != 0 and key.encode() in p.stderr and b'behind' in p.stderr)

# 5) --look-stack curves,behind has no background
flat = np.tile(np.array([64] * 3, np.uint8), (64, 64, 1)).tobytes()
p = raw(['--look-stack', 'curves,behind'], 64, 64, flat)
check("--look-stack curves,behind ends with a background error",
      p.returncode != 0 and b'background' in p.stderr)

# 6) PFX-dots-small still matches its golden hash (single frame at 1.5 s)
want = None
for line in open(ROOT + '/tests/golden.sha256'):
    if line.startswith('look-PFX-dots-small '):
        want = line.split()[1]
got = raw(['--look', 'PFX-dots-small'], W, H, open(T + '/frame.raw', 'rb').read())
check("PFX-dots-small matches tests/golden.sha256",
      got.returncode == 0 and want is not None and hashlib.sha256(got.stdout).hexdigest() == want)
sys.exit(0 if ok else 1)
EOF
exit $fail
