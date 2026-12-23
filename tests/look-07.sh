#!/bin/bash
# tests/look-07.sh: ccball `key` (p12 key_lo, p13 key_hi), `relief`
# (p14 relief_r, p15 relief_amp), `sway` (p16 sway_deg, p17 sway_period)
# and `rows` (p18 ratio: row pitch = ratio x column pitch) and
# and `shimmer` (p19 amplitude: per-dot brightness flicker) and the
# `matte` stage (p0 level: Vision person mask from the source frame,
# background scaled to level; 0 = off).
# Brightness below lo goes black, above hi is kept, smoothstep between,
# applied to the cell-centre colour before dotting. Off (no key sets, or
# key_lo=0 key_hi=0) is byte-identical to plain ccball. Bad pairs are
# rejected: lo >= hi, lo/hi outside 0..1, only one of lo/hi, or a
# --look-set with no stage.key=value.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look07.XXXXXX); trap 'rm -rf "$T"' EXIT
if [ -x /tmp/dotfx-venv/bin/python ]; then PY=/tmp/dotfx-venv/bin/python; else PY=$(command -v python3); fi

"$PY" - "$ROOT/dotpipe/dotpipe" <<'EOF' || fail=1
import subprocess, sys
import numpy as np
BIN = sys.argv[1]
def run(flags, w, h, data):
    p = subprocess.run([BIN, '-w', str(w), '-h', str(h), '--fps', '30', *flags],
                       input=data, capture_output=True)
    if p.returncode != 0:
        print("FAIL: dotpipe", flags, p.stderr.decode()[:300]); sys.exit(1)
    raw = np.frombuffer(p.stdout, np.uint8)
    assert len(raw) % (w*h*3) == 0, len(raw)
    return raw.reshape(-1, h, w, 3).astype(np.float32)
def rejected(flags, w=128, h=128):
    p = subprocess.run([BIN, '-w', str(w), '-h', str(h), '--fps', '30', *flags],
                       input=np.zeros((h, w, 3), np.uint8).tobytes(), capture_output=True)
    return p.returncode != 0
ok = True
def check(name, cond):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name); ok = ok and cond

base = ['--look-stack', 'ccball', '--look-set', 'ccball.pitch_px=3.6', 'ccball.size=110',
        'ccball.shading=-50', 'ccball.displace=58']
key_on = ['ccball.key_lo=0.12', 'ccball.key_hi=0.35']  # start values
def grey(v):
    return np.full((128, 128, 3), v, np.uint8).tobytes()

# off: explicit 0,0 and no key sets are byte-identical
a = run(base, 128, 128, grey(128))
b = run(base + ['ccball.key_lo=0', 'ccball.key_hi=0'], 128, 128, grey(128))
check("key off (0,0) = no key flag, byte-identical", np.array_equal(a, b))
# on (start values) changes a mid-tone (51/255 = 0.20, between lo and hi)
check("key on start values changes mid-tone output",
      not np.array_equal(run(base, 128, 128, grey(51)),
                         run(base + key_on, 128, 128, grey(51))))
# below lo (30/255 = 0.117 < 0.12) goes black
check("key on: below lo goes black",
      np.all(run(base + key_on, 128, 128, grey(30)) == 0))
# above hi (200/255 = 0.784 > 0.35) is kept: identical to off
check("key on: above hi kept (identical to off)",
      np.array_equal(run(base, 128, 128, grey(200)),
                     run(base + key_on, 128, 128, grey(200))))
# bad values rejected
check("key lo > hi rejected", rejected(base + ['ccball.key_lo=0.35', 'ccball.key_hi=0.12']))
check("key lo == hi rejected", rejected(base + ['ccball.key_lo=0.2', 'ccball.key_hi=0.2']))
check("key lo < 0 rejected", rejected(base + ['ccball.key_lo=-0.1', 'ccball.key_hi=0.35']))
check("key hi > 1 rejected", rejected(base + ['ccball.key_lo=0.12', 'ccball.key_hi=1.1']))
check("key via p12/p13 lo >= hi rejected", rejected(base + ['ccball.p12=0.35', 'ccball.p13=0.12']))
check("key lo only rejected", rejected(base + ['ccball.key_lo=0.12']))
check("key hi only rejected", rejected(base + ['ccball.key_hi=0.35']))
check("--look-set with no argument rejected", rejected(base + ['--look-set']))
# relief: depth from brightness blurred by relief_r px @720, scaled by
# relief_amp; when on it replaces displace as the depth driver. Off
# (no relief sets, or relief_r=0 relief_amp=0) is byte-identical.
relief_on = ['ccball.relief_r=10', 'ccball.relief_amp=150']  # start values
def half_tone():
    img = np.zeros((128, 128, 3), np.uint8)
    img[:, :64] = 30; img[:, 64:] = 220
    return img.tobytes()
# off: explicit 0,0 and no relief sets are byte-identical, with key on too
check("relief off (0,0) = no relief flag, byte-identical",
      np.array_equal(run(base, 128, 128, half_tone()),
                     run(base + ['ccball.relief_r=0', 'ccball.relief_amp=0'], 128, 128, half_tone())))
check("relief off (0,0) preserves key-on output",
      np.array_equal(run(base + key_on, 128, 128, grey(51)),
                     run(base + key_on + ['ccball.relief_r=0', 'ccball.relief_amp=0'], 128, 128, grey(51))))
# on (start values) changes output
check("relief on start values changes output",
      not np.array_equal(run(base, 128, 128, half_tone()),
                         run(base + relief_on, 128, 128, half_tone())))
# bad values rejected
check("relief r = 0 rejected", rejected(base + ['ccball.relief_r=0', 'ccball.relief_amp=150']))
check("relief r < 0 rejected", rejected(base + ['ccball.relief_r=-1', 'ccball.relief_amp=150']))
check("relief amp = 0 rejected", rejected(base + ['ccball.relief_r=10', 'ccball.relief_amp=0']))
check("relief amp < 0 rejected", rejected(base + ['ccball.relief_r=10', 'ccball.relief_amp=-5']))
check("relief via p14/p15 r = 0 rejected", rejected(base + ['ccball.p14=0', 'ccball.p15=150']))
check("relief r only rejected", rejected(base + ['ccball.relief_r=10']))
check("relief amp only rejected", rejected(base + ['ccball.relief_amp=150']))
check("relief p14 only rejected", rejected(base + ['ccball.p14=10']))
# sway: yaw by sway_deg, pitch half that, angle deg*cos(2*pi*t/period)
# with t=frame/30. Depth is relief when set, else displace. Off (no sway
# sets, or sway_deg=0 sway_period=0) is byte-identical.
sway_on = ['ccball.sway_deg=6', 'ccball.sway_period=4']  # start values
# off: explicit 0,0 and no sway sets are byte-identical, relief-on too
check("sway off (0,0) = no sway flag, byte-identical",
      np.array_equal(run(base, 128, 128, half_tone()),
                     run(base + ['ccball.sway_deg=0', 'ccball.sway_period=0'], 128, 128, half_tone())))
check("sway off (0,0) preserves relief-on output",
      np.array_equal(run(base + relief_on, 128, 128, half_tone()),
                     run(base + relief_on + ['ccball.sway_deg=0', 'ccball.sway_period=0'], 128, 128, half_tone())))
# on (start values) changes output, with displace depth and with relief
check("sway on start values changes output",
      not np.array_equal(run(base, 128, 128, half_tone()),
                         run(base + sway_on, 128, 128, half_tone())))
check("sway on start values changes relief-on output",
      not np.array_equal(run(base + relief_on, 128, 128, half_tone()),
                         run(base + relief_on + sway_on, 128, 128, half_tone())))
# bad values rejected
check("sway deg = 0 rejected", rejected(base + ['ccball.sway_deg=0', 'ccball.sway_period=4']))
check("sway deg < 0 rejected", rejected(base + ['ccball.sway_deg=-1', 'ccball.sway_period=4']))
check("sway period = 0 rejected", rejected(base + ['ccball.sway_deg=6', 'ccball.sway_period=0']))
check("sway period < 0 rejected", rejected(base + ['ccball.sway_deg=6', 'ccball.sway_period=-1']))
check("sway via p16/p17 deg = 0 rejected", rejected(base + ['ccball.p16=0', 'ccball.p17=4']))
check("sway deg only rejected", rejected(base + ['ccball.sway_deg=6']))
check("sway period only rejected", rejected(base + ['ccball.sway_period=4']))
check("sway p16 only rejected", rejected(base + ['ccball.p16=6']))
# rows: row pitch = ratio x column pitch (start 2.0). The bend comes
# from the depth projection (displace / relief / sway), not a pattern.
# Off = flag omitted (default p18=0, square lattice). ratio 1.0 keeps
# the square lattice and is byte-identical to off.
rows_on = ['ccball.rows=2.0']  # start value
check("rows ratio 1.0 = no rows flag, byte-identical",
      np.array_equal(run(base, 128, 128, half_tone()),
                     run(base + ['ccball.rows=1.0'], 128, 128, half_tone())))
check("rows on start value changes output",
      not np.array_equal(run(base, 128, 128, half_tone()),
                         run(base + rows_on, 128, 128, half_tone())))
check("rows on start value changes relief-on output",
      not np.array_equal(run(base + relief_on, 128, 128, half_tone()),
                         run(base + relief_on + rows_on, 128, 128, half_tone())))
check("rows on start value changes sway-on output",
      not np.array_equal(run(base + sway_on, 128, 128, half_tone()),
                         run(base + sway_on + rows_on, 128, 128, half_tone())))
check("rows via p18 changes output",
      not np.array_equal(run(base, 128, 128, half_tone()),
                         run(base + ['ccball.p18=2.0'], 128, 128, half_tone())))
# bad values rejected: ratio <= 0 or non-finite, or a bare --look-set
check("rows = 0 rejected", rejected(base + ['ccball.rows=0']))
check("rows < 0 rejected", rejected(base + ['ccball.rows=-1']))
check("rows nan rejected", rejected(base + ['ccball.rows=nan']))
check("rows inf rejected", rejected(base + ['ccball.rows=inf']))
check("rows via p18 = 0 rejected", rejected(base + ['ccball.p18=0']))
check("rows via p18 < 0 rejected", rejected(base + ['ccball.p18=-2']))
check("rows missing argument rejected", rejected(base + ['--look-set']))
# shimmer: per-dot brightness flicker, hash of dot identity (ci,cj) +
# frame/3 bucket, scaled by source brightness. Start 0.25. Off = flag
# omitted or shimmer=0 (p19=0), byte-identical. Bucket = frame/3, so
# frames 0,1,2 share a value and frame 3 gets a new one.
shimmer_on = ['ccball.shimmer=0.25']  # start value
check("shimmer off (0) = no shimmer flag, byte-identical",
      np.array_equal(run(base, 128, 128, half_tone()),
                     run(base + ['ccball.shimmer=0'], 128, 128, half_tone())))
check("shimmer on start value changes bright output",
      not np.array_equal(run(base, 128, 128, grey(220)),
                         run(base + shimmer_on, 128, 128, grey(220))))
check("shimmer on start value changes half-tone output",
      not np.array_equal(run(base, 128, 128, half_tone()),
                         run(base + shimmer_on, 128, 128, half_tone())))
check("shimmer via p19 changes output",
      not np.array_equal(run(base, 128, 128, grey(220)),
                         run(base + ['ccball.p19=0.25'], 128, 128, grey(220))))
check("shimmer on changes relief-on output",
      not np.array_equal(run(base + relief_on, 128, 128, half_tone()),
                         run(base + relief_on + shimmer_on, 128, 128, half_tone())))
check("shimmer on changes sway-on output",
      not np.array_equal(run(base + sway_on, 128, 128, half_tone()),
                         run(base + sway_on + shimmer_on, 128, 128, half_tone())))
# bucketed: same static input fed 4 frames; 0,1,2 in bucket 0, 3 in bucket 1
frames = run(base + shimmer_on, 128, 128, grey(220) * 4)
check("shimmer bucketed: frames 0 and 1 identical", np.array_equal(frames[0], frames[1]))
check("shimmer bucketed: frames 0 and 2 identical", np.array_equal(frames[0], frames[2]))
check("shimmer bucketed: frame 3 differs from frame 0", not np.array_equal(frames[0], frames[3]))
# bad values rejected: amplitude < 0 or > 1, or non-finite, or bare --look-set
check("shimmer < 0 rejected", rejected(base + ['ccball.shimmer=-0.1']))
check("shimmer > 1 rejected", rejected(base + ['ccball.shimmer=1.1']))
check("shimmer nan rejected", rejected(base + ['ccball.shimmer=nan']))
check("shimmer inf rejected", rejected(base + ['ccball.shimmer=inf']))
check("shimmer via p19 < 0 rejected", rejected(base + ['ccball.p19=-1']))
check("shimmer via p19 > 1 rejected", rejected(base + ['ccball.p19=1.5']))
check("shimmer missing argument rejected", rejected(base + ['--look-set']))
# matte: own stage (matte,ccball), Vision person mask from the actual
# source frame; background scaled to level, start 0.08. Off = stage
# absent, or level 0 / unset (default), byte-identical and Vision is
# not called. Solid grey has no person, so 0.08 scales it all.
matte_base = ['--look-stack', 'matte,ccball', '--look-set', 'ccball.pitch_px=3.6',
              'ccball.size=110', 'ccball.shading=-50', 'ccball.displace=58']
matte_on = ['matte.level=0.08']  # start value
check("matte off (level 0) = no matte stage, byte-identical",
      np.array_equal(run(base, 128, 128, grey(128)),
                     run(matte_base + ['matte.level=0'], 128, 128, grey(128))))
check("matte default (unset) = no matte stage, byte-identical",
      np.array_equal(run(base, 128, 128, grey(128)),
                     run(matte_base, 128, 128, grey(128))))
check("matte on start value changes output",
      not np.array_equal(run(base, 128, 128, grey(128)),
                         run(matte_base + matte_on, 128, 128, grey(128))))
check("matte on start value changes half-tone output",
      not np.array_equal(run(base, 128, 128, half_tone()),
                         run(matte_base + matte_on, 128, 128, half_tone())))
check("matte via p0 changes output",
      not np.array_equal(run(base, 128, 128, grey(128)),
                         run(matte_base + ['matte.p0=0.08'], 128, 128, grey(128))))
# bad values rejected: level < 0 or > 1, non-finite, or missing argument
check("matte level < 0 rejected", rejected(matte_base + ['matte.level=-0.1']))
check("matte level > 1 rejected", rejected(matte_base + ['matte.level=1.1']))
check("matte level nan rejected", rejected(matte_base + ['matte.level=nan']))
check("matte level inf rejected", rejected(matte_base + ['matte.level=inf']))
check("matte via p0 < 0 rejected", rejected(matte_base + ['matte.p0=-0.1']))
check("matte via p0 > 1 rejected", rejected(matte_base + ['matte.p0=1.5']))
check("matte missing argument rejected", rejected(matte_base + ['--look-set']))
sys.exit(0 if ok else 1)
EOF
exit $fail
