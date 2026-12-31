#!/bin/bash
# tests/look-10.sh: ccball.follow (p26, plan/follow.md step 1, person).
# The grid shifts with the face, so a shifted input stays aligned around it.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look10.XXXXXX); trap 'rm -rf "$T"' EXIT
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
frame = np.frombuffer(open(f"{T}/frame.raw", "rb").read(), np.uint8).reshape(H, W, 3)
base = ['--look-stack', 'ccball', '--look-set', 'ccball.pitch_px=16',
        'ccball.size_min=15', 'ccball.size_max=95', 'ccball.shading=0',
        'ccball.sway_deg=0', 'ccball.sway_period=0', 'ccball.relief_r=0',
        'ccball.relief_amp=0', 'ccball.displace=0', 'ccball.scatter=0']
def shift(img, dx, dy):
    return np.pad(img, ((dy, 0), (dx, 0), (0, 0)), mode='edge')[:H, :W]
# frame 1, then the same frame shifted right 5, down 3 (edge repeat)
pair = np.concatenate([frame, shift(frame, 5, 3)])
def face_diff(flags):
    o = run(flags, W, H, pair.tobytes()).astype(float)
    reg = (slice(430, 615), slice(260, 440))  # inside the face at 1.5 s
    return float(np.abs(shift(o[0], 5, 3)[reg] - o[1][reg]).mean())
d0 = face_diff(base + ['ccball.follow=0'])
d1 = face_diff(base + ['ccball.follow=1'])
check(f"follow=1 aligns better around the face ({d1:.1f} < half of {d0:.1f})", d1 < 0.5 * d0)
ten = open(f"{T}/frames.raw", "rb").read()
check("follow=0 = unset, byte for byte (10 frames)",
      np.array_equal(run(base + ['ccball.follow=0'], W, H, ten),
                     run(base, W, H, ten)))
grey = np.full((256, 256, 3), 128, np.uint8).tobytes()
check("follow=1 on flat grey (no face) = follow=0",
      np.array_equal(run(base + ['ccball.follow=0'], 256, 256, grey),
                     run(base + ['ccball.follow=1'], 256, 256, grey)))
for bad in ('0.5', '2', 'nan'):
    p = raw(base + [f'ccball.follow={bad}'], 256, 256, grey)
    check(f"follow={bad} refused", p.returncode != 0)
check("follow=1 deterministic over 10 frames",
      np.array_equal(run(base + ['ccball.follow=1'], W, H, ten),
                     run(base + ['ccball.follow=1'], W, H, ten)))
# --subject any (follow step 2): tracker follows the cutout, not a head.
any = ['--subject', 'any']
def any_follow(v):
    return base + any + ['--look-set', f'ccball.follow={v}']
check("any follow=0 = any without it, byte for byte (10 frames)",
      np.array_equal(run(any_follow('0'), W, H, ten), run(base + any, W, H, ten)))
p = raw(any_follow('1'), W, H, ten)
check("any follow=1 over 10 frames exits 0", p.returncode == 0)
check("any follow=1 deterministic over 10 frames",
      np.array_equal(run(any_follow('1'), W, H, ten), run(any_follow('1'), W, H, ten)))
check("any follow=1 differs from follow=0",
      not np.array_equal(run(any_follow('1'), W, H, ten), run(any_follow('0'), W, H, ten)))
check("any follow=1 on flat grey = follow=0",
      np.array_equal(run(any_follow('0'), 256, 256, grey), run(any_follow('1'), 256, 256, grey)))
sys.exit(0 if ok else 1)
EOF
exit $fail
