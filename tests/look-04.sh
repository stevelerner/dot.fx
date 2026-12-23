#!/bin/bash
# tests/look-04.sh: --look-anim time engine. Flat grey 128 through a
# single exposure stage; keyframe interpolation (linear / easeInOut /
# hold / default ease), wiggle determinism + variation, posterize hold.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look04.XXXXXX); trap 'rm -rf "$T"' EXIT
if [ -x /Volumes/external/code/repos/plans/dot.fx-particlefx/.venv/bin/python ]; then
    PY=/Volumes/external/code/repos/plans/dot.fx-particlefx/.venv/bin/python
elif [ -x /tmp/dotfx-venv/bin/python ]; then
    PY=/tmp/dotfx-venv/bin/python
else
    PY=$(command -v python3)
fi

"$PY" - "$ROOT/dotpipe/dotpipe" "$T" <<'EOF' || fail=1
import subprocess, sys
import numpy as np
BIN, T = sys.argv[1], sys.argv[2]
def run(flags, w=64, h=64, frames=21, grey=128):
    data = np.full((frames, h, w, 3), grey, np.uint8).tobytes()
    p = subprocess.run([BIN, '-w', str(w), '-h', str(h), '--fps', '30', *flags],
                       input=data, capture_output=True)
    if p.returncode != 0:
        print("FAIL: dotpipe", flags, p.stderr.decode()[:300]); sys.exit(1)
    assert len(p.stdout) == frames * w * h * 3, len(p.stdout)
    return np.frombuffer(p.stdout, np.uint8).reshape(frames, h, w, 3).astype(np.float32)
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and cond
def val(out, f): return float(out[f, 32, 32, 0])

EXP = ['--look-stack', 'exposure']
# linear: 0:0 -> 10:1.0, frame 5 = exposure 0.5 -> 128 * 2^0.5 = 181
out = run(EXP + ['--look-anim', 'exposure.exposure=0:0,10:1.0:linear'])
check(f"linear frame 5 = {val(out,5):.0f} (expect 181 +/- 1)", abs(val(out,5) - 181) <= 1)
# easeInOut: frame 2, t=0.2 -> smoothstep 0.104 -> 128 * 2^0.104 = 136
out = run(EXP + ['--look-anim', 'exposure.exposure=0:0,10:1.0:easeInOut'])
check(f"easeInOut frame 2 = {val(out,2):.0f} (expect 138 +/- 1)", abs(val(out,2) - 138) <= 1)
# default ease is easeInOut
out = run(EXP + ['--look-anim', 'exposure.exposure=0:0,10:1.0'])
check(f"default ease frame 2 = {val(out,2):.0f} (expect 138 +/- 1)", abs(val(out,2) - 138) <= 1)
# hold: frames 0-9 stay at 0, frame 10 jumps to 1.0
out = run(EXP + ['--look-anim', 'exposure.exposure=0:0,10:1.0:hold'])
check("hold frames 0-9 all 128", np.all(out[:10, 32, 32, 0] == 128))
check(f"hold frame 10 = {val(out,10):.0f} (expect 255)", val(out,10) == 255)
# wiggle: deterministic across runs, and varies across frames
a = run(EXP + ['--look-anim', 'exposure.exposure=wiggle(1,0.5,7)'])
b = run(EXP + ['--look-anim', 'exposure.exposure=wiggle(1,0.5,7)'])
check("wiggle repeatable (byte-equal runs)", np.array_equal(a, b))
check(f"wiggle varies (min {a[:,32,32,0].min():.0f} max {a[:,32,32,0].max():.0f})",
      a[:, 32, 32, 0].max() - a[:, 32, 32, 0].min() > 10)
# posterize(10) at 30 fps: hold 3 frames; frames 0,1,2 equal, frame 3 differs
out = run(EXP + ['--look-anim', 'exposure.exposure=posterize(10):0:0,20:1.0'])
check("posterize frames 0,1,2 equal", val(out,0) == val(out,1) == val(out,2))
check(f"posterize frame 3 differs from frame 0 ({val(out,3):.0f} vs {val(out,0):.0f})",
      val(out,3) != val(out,0))
sys.exit(0 if ok else 1)
EOF
exit $fail
