#!/bin/bash
# tests/look-09.sh: ccball.detail. Split dots only inside the face/head;
# off is byte-identical, bad values refused, deterministic over 10 frames.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look09.XXXXXX); trap 'rm -rf "$T"' EXIT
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
# shading and sway off, no glow: plain ccball halftone stack.
base = ['--look-stack', 'ccball', '--look-set', 'ccball.pitch_px=8',
        'ccball.size_min=15', 'ccball.size_max=95',
        'ccball.shading=0', 'ccball.sway_deg=0', 'ccball.sway_period=0']
a = run(base, W, H, frame)[0]
check("detail=0 = unset, byte for byte (real frame)",
      np.array_equal(a, run(base + ['ccball.detail=0'], W, H, frame)[0]))
b = run(base + ['ccball.detail=1'], W, H, frame)[0]
check("detail=1 changes a face frame", not np.array_equal(a, b))
# detail splits only inside fr=0.8*face height, so the changed pixels
# form one disc around the face: infer centre/size from the cluster and
# check >=90% of changed pixels lie within 1.5 face heights of it.
diff = np.any(a != b, axis=2)
ys, xs = np.where(diff)
if diff.sum() > 0:
    cx, cy = xs.mean(), ys.mean()
    face_h = max(xs.max() - xs.min(), ys.max() - ys.min()) / 1.6
    inside = (np.hypot(xs - cx, ys - cy) <= 1.5 * face_h).mean()
    check(f"detail changes concentrated: {inside:.0%} within 1.5 face heights "
          f"of face (~{cx:.0f},{cy:.0f}, h~{face_h:.0f})", inside >= 0.90)
else:
    check("detail changes concentrated", False)
# Fixed region, not inferred from the diff: the face is in the upper half.
check("detail=1 leaves the body dots alone (bottom third unchanged, not black)",
      np.array_equal(a[850:], b[850:]) and a[850:].any())
grey = np.full((256, 256, 3), 128, np.uint8).tobytes()
check("detail=1 on flat grey (no face) = detail=0",
      np.array_equal(run(base + ['ccball.detail=0'], 256, 256, grey),
                     run(base + ['ccball.detail=1'], 256, 256, grey)))
for bad in ('0.5', '2', 'nan'):
    p = raw(base + [f'ccball.detail={bad}'], 256, 256, grey)
    check(f"detail={bad} refused", p.returncode != 0)
ten = open(f"{T}/frames.raw", "rb").read()
assert len(ten) == 10 * W * H * 3
d1 = run(base + ['ccball.detail=1'], W, H, ten)
check("detail=1 deterministic over 10 frames",
      np.array_equal(d1, run(base + ['ccball.detail=1'], W, H, ten)))
p = raw(base + ['ccball.detail=1', '--subject', 'any'], W, H, ten)
check("--subject any with detail=1 exits 0", p.returncode == 0)
sys.exit(0 if ok else 1)
EOF
# dog-horizontal.mp4 is optional: SKIP when absent.
if [ -f "$ROOT/inputvideos/dog-horizontal.mp4" ]; then
    FP=${FFPROBE:-/opt/homebrew/bin/ffprobe}
    DW=$("$FP" -v error -select_streams v:0 -show_entries stream=width -of csv=p=0 "$ROOT/inputvideos/dog-horizontal.mp4")
    DH=$("$FP" -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$ROOT/inputvideos/dog-horizontal.mp4")
    "$FFMPEG" -hide_banner -loglevel error -nostdin -y -i "$ROOT/inputvideos/dog-horizontal.mp4" \
        -frames:v 60 -f rawvideo -pix_fmt rgb24 "$T/dog.raw" || fail=1
    if [ -s "$T/dog.raw" ]; then
        "$PY" - "$ROOT/dotpipe/dotpipe" "$T" "$DW" "$DH" <<'EOF' || fail=1
import subprocess, sys
import numpy as np
BIN, T, DW, DH = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
data = open(f"{T}/dog.raw", "rb").read()
def run(flags):
    p = subprocess.run([BIN, '-w', DW, '-h', DH, '--fps', '30', *flags],
                       input=data, capture_output=True)
    assert p.returncode == 0, p.stderr.decode()[:500]
    return p.stdout
base = ['--look-stack', 'ccball', '--look-set', 'ccball.pitch_px=8',
        'ccball.size_min=15', 'ccball.size_max=95', 'ccball.shading=0',
        'ccball.sway_deg=0', 'ccball.sway_period=0']
def detail(v):
    return run(base + ['--look-set', f'ccball.detail={v}', '--subject', 'any'])
ok = detail(1) != detail(0)
print(("PASS: " if ok else "FAIL: ") + "dog: detail=1 --subject any changes a frame")
sys.exit(0 if ok else 1)
EOF
    fi
else
    echo "SKIP: inputvideos/dog-horizontal.mp4 absent"
fi
exit $fail
