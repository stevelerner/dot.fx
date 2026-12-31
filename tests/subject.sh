#!/bin/bash
# tests/subject.sh: --subject person|any cutout (plan/subject.md step 1).
# person is byte-identical to no flag; any is deterministic and never
# errors on a frame with no object; bad values / missing value / no look
# are refused; matte.level=0 makes any equal person.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/subject.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -i "$INPUT" \
    -frames:v 10 -f rawvideo -pix_fmt rgb24 "$T/frames.raw" || exit 1

"$PY" - "$ROOT/dotpipe/dotpipe" "$T" <<'EOF' || fail=1
import subprocess, sys
import numpy as np
BIN, T = sys.argv[1], sys.argv[2]
W, H = 720, 1280
def raw(flags, data):
    return subprocess.run([BIN, '-w', str(W), '-h', str(H), '--fps', '30', *flags],
                          input=data, capture_output=True)
def run(flags, data):
    p = raw(flags, data)
    if p.returncode != 0 or len(p.stdout) != len(data):
        print("FAIL: dotpipe failed:", ' '.join(flags), p.stderr.decode()[:1000]); sys.exit(1)
    return p.stdout
def rejected(flags, w=128, h=128):
    p = subprocess.run([BIN, '-w', str(w), '-h', str(h), '--fps', '30', *flags],
                       input=np.zeros((h, w, 3), np.uint8).tobytes(), capture_output=True)
    return p.returncode != 0
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and bool(cond)

data = open(f"{T}/frames.raw", "rb").read()
assert len(data) == 10 * W * H * 3, len(data)
base = ['--look', 'PFX-matrix-dots']
check("person = no flag, byte for byte (10 frames)",
      run(base + ['--subject', 'person'], data) == run(base, data))
a = run(base + ['--subject', 'any'], data)
check("any runs on the same 10 frames", len(a) == len(data))
check("any deterministic on the same frames",
      a == run(base + ['--subject', 'any'], data))
grey = np.full((128, 128, 3), 128, np.uint8).tobytes()
p = subprocess.run([BIN, '-w', '128', '-h', '128', '--fps', '30',
                    '--look', 'PFX-matrix-dots', '--subject', 'any'],
                   input=grey * 3, capture_output=True)
check("any on flat grey exits 0", p.returncode == 0 and len(p.stdout) == len(grey) * 3)
check("--subject cat rejected", rejected(base + ['--subject', 'cat']))
check("--subject with no value rejected", rejected(base + ['--subject']))
check("--subject any without a look rejected", rejected(['--subject', 'any']))
off = ['--look', 'PFX-matrix-dots', '--look-set', 'matte.level=0']
check("matte.level=0: any = person",
      run(off + ['--subject', 'any'], data) == run(off + ['--subject', 'person'], data))
sys.exit(0 if ok else 1)
EOF
exit $fail
