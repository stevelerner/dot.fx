#!/bin/bash
# tests/look-10.sh: ccball.follow. The grid shifts with the face, so a
# shifted input stays aligned around it; off is byte-identical, bad
# values refused, deterministic, and --subject any follows the cutout.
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
# --subject any: tracker follows the cutout, not a head.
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
# S4 (test first): left half is the same picture in every frame; the right
# half is that picture scaled around its centre, cropped or padded with
# black to 720x1280. Stream A keeps it at 95%; stream B grows 95% to 105%.
def scale_centre(img, s):
    h, w = img.shape[:2]
    cx, cy = (w - 1) / 2.0, (h - 1) / 2.0
    xs = cx + (np.arange(w, dtype=np.float64) - cx) / s
    ys = cy + (np.arange(h, dtype=np.float64) - cy) / s
    x0 = np.floor(xs).astype(np.int64); y0 = np.floor(ys).astype(np.int64)
    x1 = np.minimum(x0 + 1, w - 1); y1 = np.minimum(y0 + 1, h - 1)
    x0c = np.clip(x0, 0, w - 1); y0c = np.clip(y0, 0, h - 1)
    fx = (xs - x0)[None, :, None]; fy = (ys - y0)[:, None, None]
    src = img.astype(np.float64)
    out = (src[np.ix_(y0c, x0c)] * (1 - fy) * (1 - fx)
           + src[np.ix_(y0c, x1)] * (1 - fy) * fx
           + src[np.ix_(y1, x0c)] * fy * (1 - fx)
           + src[np.ix_(y1, x1)] * fy * fx)
    valid = (((xs >= 0) & (xs <= w - 1))[None, :, None]
             & ((ys >= 0) & (ys <= h - 1))[:, None, None])
    return np.clip(np.rint(np.where(valid, out, 0)), 0, 255).astype(np.uint8)
def shift_black(img, dx, dy):
    return np.pad(img, ((dy, 0), (dx, 0), (0, 0)), mode='constant',
                  constant_values=0)[:H, :W]
_scaled = {}
def scaled_right(s):
    if s not in _scaled:
        _scaled[s] = shift_black(scale_centre(frame, s), 8, 12)
    return _scaled[s]
W2 = 1440
stream_a = np.empty((11, H, W2, 3), np.uint8)
stream_b = np.empty((11, H, W2, 3), np.uint8)
stream_c = np.empty((11, H, W2, 3), np.uint8)
for i in range(11):
    stream_a[i, :, :W] = frame; stream_a[i, :, W:] = scaled_right(0.95)
    stream_b[i, :, :W] = frame; stream_b[i, :, W:] = scaled_right((95 + i) / 100.0)
    stream_c[i, :, :W] = frame; stream_c[i, :, W:] = scaled_right(1.05)
a_follow1 = run(base + ['ccball.follow=1'], W2, H, stream_a.tobytes())
a_follow0 = run(base + ['ccball.follow=0'], W2, H, stream_a.tobytes())
check("sensitivity: follow=1 differs from follow=0 in first 600 columns of last stream A frame",
      not np.array_equal(a_follow1[-1, :, :600], a_follow0[-1, :, :600]))
b_follow1 = run(base + ['ccball.follow=1'], W2, H, stream_b.tobytes())
c_follow1 = run(base + ['ccball.follow=1'], W2, H, stream_c.tobytes())
# Not byte-for-byte: Vision moves the same face ~1 px when the other
# half changes, and the grid moves with it, so compare magnitudes.
ab = float(np.abs(a_follow1[-1, :, :600].astype(float)
                  - b_follow1[-1, :, :600].astype(float)).mean())
ac = float(np.abs(a_follow1[-1, :, :600].astype(float)
                  - c_follow1[-1, :, :600].astype(float)).mean())
check("streams A and C follow different people", ac > 20)
check(f"follow stays on the same person when another face grows larger (ab={ab:.1f} < half of ac={ac:.1f})",
      ab < 0.5 * ac)
sys.exit(0 if ok else 1)
EOF
exit $fail
