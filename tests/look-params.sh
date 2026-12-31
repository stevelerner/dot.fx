#!/bin/bash
# tests/look-params.sh: every setting name in the T1 table (PLAN.md
# section 4) against its slot number, in --look-set and --look-anim;
# the eight wrong-slot settings must be visible; bad names refused
# with a message naming them. Input: the 1.5 s frame of model.mp4,
# 720x1280, repeated 10 times; always the last frame is compared.
# A failed case prints FAIL: and the test carries on.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look-params.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
    -frames:v 1 -f rawvideo -pix_fmt rgb24 "$T/frame.raw" || exit 1

"$PY" - "$ROOT/dotpipe/dotpipe" "$T" <<'EOF' || fail=1
import concurrent.futures, subprocess, sys
BIN, T = sys.argv[1], sys.argv[2]
W, H, FRAMES = 720, 1280, 10
one = open(T + '/frame.raw', 'rb').read()
if len(one) != W * H * 3:
    print("FAIL: frame.raw has", len(one), "bytes, want", W * H * 3); sys.exit(1)
DATA = one * FRAMES

def render(flags):
    """(last frame bytes, '') on success, (None, stderr) on failure."""
    p = subprocess.run([BIN, '-w', str(W), '-h', str(H), '--fps', '30', *flags],
                       input=DATA, capture_output=True)
    if p.returncode != 0:
        return None, p.stderr.decode(errors='replace').strip()[:500]
    if len(p.stdout) != FRAMES * W * H * 3:
        return None, "bad output length %d, want %d" % (len(p.stdout), FRAMES * W * H * 3)
    return p.stdout[-W * H * 3:], ''

ok = True
def report(name, cond, detail=''):
    global ok
    print(("PASS: " if cond else "FAIL: ") + name + ((" -- " + detail) if detail and not cond else ''))
    ok = ok and bool(cond)

def make_entry(stage, name, slot, value, extras, flag):
    key = stage + '.' + name
    if flag == '--look-set':
        main_named = '%s=%s' % (key, value)
        main_numbered = '%s.p%d=%s' % (stage, slot, value)
        extra_fmt = '%s.p%d=%s'
    else:
        main_named = '%s=0:%s' % (key, value)
        main_numbered = '%s.p%d=0:%s' % (stage, slot, value)
        extra_fmt = '%s.p%d=0:%s'
    extra_specs = [extra_fmt % (stage, pslot, pval) for pslot, pval in extras]
    named = tuple(['--look-stack', stage, flag, main_named] + extra_specs)
    numbered = tuple(['--look-stack', stage, flag, main_numbered] + extra_specs)
    if flag == '--look-set' and stage + '.' + name in PAIR_SET:
        base = ('--look-stack', stage)
    else:
        base = tuple(['--look-stack', stage] + ([flag] + extra_specs if extra_specs else []))
    if flag == '--look-set':
        label = '--look-set %s=%s equals p%d=%s' % (key, value, slot, value)
    else:
        label = '--look-anim %s=0:%s equals p%d=0:%s' % (key, value, slot, value)
    return (label, named, numbered, base)

# 1) name against number. (stage, name, slot, value, extras)
#    Extras are (slot, value) set by number, pN, on both sides: the
#    pair members (key_lo/key_hi, relief_r/relief_amp, sway_deg/sway_period)
#    must be set together, and gated settings (sparkle gain needs prob,
#    rowtear duty needs amount, ...) need their gate open on both sides
#    or both runs are identity and the comparison proves nothing.
#    glow colour slots 3..5 and gradmap stops 0..14 are constants only:
#    no setting name, so they are not in this list.
CASES = [
    # curves
    ('curves', 'pt0x', 0, '0.1', []), ('curves', 'pt0y', 1, '0.1', []),
    ('curves', 'pt1x', 2, '0.4', []), ('curves', 'pt1y', 3, '0.4', []),
    ('curves', 'pt2x', 4, '0.6', []), ('curves', 'pt2y', 5, '0.6', []),
    ('curves', 'pt3x', 6, '0.9', []), ('curves', 'pt3y', 7, '0.9', []),
    # exposure
    ('exposure', 'exposure', 0, '0.5', []),
    ('exposure', 'offset', 1, '0.1', []),
    ('exposure', 'gamma', 2, '1.5', []),
    # transform
    ('transform', 'scale', 0, '120', []),
    # ccball
    ('ccball', 'pitch_px', 0, '12', []),
    ('ccball', 'size', 1, '60', []),
    ('ccball', 'shading', 2, '-40', []),
    ('ccball', 'displace', 3, '20', []),
    ('ccball', 'property', 4, '1', []),
    ('ccball', 'scatter', 5, '4', []),
    ('ccball', 'coloring', 6, '1', []),
    ('ccball', 'contour_amp', 7, '10', [(11, '1')]),
    ('ccball', 'contour_period', 8, '80', [(7, '10'), (11, '1')]),
    ('ccball', 'contour_speed', 9, '0.5', [(7, '10'), (11, '1')]),
    ('ccball', 'contour_dir', 10, '1', [(7, '10'), (11, '1')]),
    ('ccball', 'contour_weight', 11, '1.2', [(7, '10')]),
    ('ccball', 'key_lo', 12, '0.2', [(13, '0.6')]),
    ('ccball', 'key_hi', 13, '0.6', [(12, '0.2')]),
    ('ccball', 'relief_r', 14, '10', [(15, '150')]),
    ('ccball', 'relief_amp', 15, '150', [(14, '10')]),
    ('ccball', 'sway_deg', 16, '5', [(17, '3')]),
    ('ccball', 'sway_period', 17, '3', [(16, '5')]),
    ('ccball', 'rows', 18, '2', []),
    ('ccball', 'shimmer', 19, '0.4', []),
    ('ccball', 'size_min', 20, '20', [(21, '95')]),
    ('ccball', 'size_max', 21, '80', []),
    ('ccball', 'size_gamma', 22, '0.7', [(21, '95')]),
    ('ccball', 'ink_floor', 23, '0.4', [(21, '95')]),
    ('ccball', 'cell_avg', 24, '0', [(21, '95')]),
    ('ccball', 'detail', 25, '1', [(21, '95'), (0, '12')]),
    ('ccball', 'follow', 26, '1', [(21, '95')]),
    ('ccball', 'body', 27, '1', [(21, '95'), (14, '10'), (15, '150')]),
    # tint
    ('tint', 'black_r', 0, '10', []), ('tint', 'black_g', 1, '20', []),
    ('tint', 'black_b', 2, '30', []), ('tint', 'white_r', 3, '200', []),
    ('tint', 'white_g', 4, '210', []), ('tint', 'white_b', 5, '220', []),
    ('tint', 'amount', 6, '0.5', []),
    # glow
    ('glow', 'threshold', 0, '30', [(1, '40')]),
    ('glow', 'radius', 1, '20', []),
    ('glow', 'intensity', 2, '1.2', []),
    ('glow', 'amount', 6, '0.5', []),
    # qca
    ('qca', 'scale', 0, '120', []),
    # diffuse
    ('diffuse', 'error_across', 0, '0.3', []),
    ('diffuse', 'count', 1, '2', []),
    # edges
    ('edges', 'amount', 0, '0.5', []),
    # radialblur
    ('radialblur', 'amount', 0, '20', []),
    ('radialblur', 'taps', 1, '8', [(0, '20')]),
    # composite
    ('composite', 'opacity', 0, '0.5', [(1, '1')]),
    ('composite', 'mode', 1, '1', []),
    # hueshift
    ('hueshift', 'angle', 0, '45', []),
    # bands
    ('bands', 'period', 0, '32', [(3, '1')]),
    ('bands', 'width', 1, '0.4', [(3, '1')]),
    ('bands', 'speed', 2, '1.5', [(3, '1')]),
    ('bands', 'gain', 3, '0.8', []),
    ('bands', 'mode', 4, '1', [(3, '1')]),
    ('bands', 'slant', 5, '1', [(3, '1')]),
    # gradmap
    ('gradmap', 'amount', 15, '0.5', []),
    # pulse
    ('pulse', 'period', 0, '1.5', [(1, '0.5')]),
    ('pulse', 'depth', 1, '0.4', []),
    ('pulse', 'posterize', 2, '4', [(1, '0.5')]),
    ('pulse', 'lift', 3, '0.2', [(1, '0.5')]),
    # rowtear
    ('rowtear', 'amount', 0, '20', [(1, '1')]),
    ('rowtear', 'duty', 1, '0.7', [(0, '20')]),
    ('rowtear', 'bursts', 2, '2', [(0, '20'), (1, '1')]),
    ('rowtear', 'band', 3, '16', [(0, '20'), (1, '1')]),
    # rgbdots
    ('rgbdots', 'split', 0, '4', [(2, '0.6')]),
    ('rgbdots', 'pitch', 1, '12', [(2, '0.6')]),
    ('rgbdots', 'strength', 2, '0.6', []),
    # scan
    ('scan', 'speed', 0, '1.5', []),
    ('scan', 'thickness', 1, '48', []),
    ('scan', 'intensity', 2, '0.7', []),
    ('scan', 'mode', 3, '1', []),
    ('scan', 'width', 5, '0.5', [(3, '2')]),
    # sparkle
    ('sparkle', 'pitch', 0, '16', [(1, '0.5')]),
    ('sparkle', 'prob', 1, '0.3', []),
    ('sparkle', 'gain', 2, '3', [(1, '0.5')]),
    # matte
    ('matte', 'level', 0, '0.5', []),
    # dashes
    ('dashes', 'carry', 0, '0.5', []),
    ('dashes', 'cell_w', 1, '8', []),
    ('dashes', 'cell_h', 2, '8', []),
    ('dashes', 'dash_h', 3, '2', []),
    ('dashes', 'wave_amp', 4, '5', []),
    ('dashes', 'wave_period', 5, '80', [(4, '5')]),
    ('dashes', 'wave_speed', 6, '1.5', [(4, '5')]),
]
# --look-set takes words for these; leave them out of the --look-set
# comparison (scan.mode is the exception: it takes 0/1 there too).
SET_WORDS = {'ccball.property', 'ccball.coloring', 'bands.mode', 'composite.mode'}
# --look-set refuses half a pair, so these six bases are the plain stage.
PAIR_SET = {'ccball.key_lo', 'ccball.key_hi', 'ccball.relief_r',
            'ccball.relief_amp', 'ccball.sway_deg', 'ccball.sway_period'}

# Render every unique flag set (named, numbered and the extras-only base
# for each entry) once, in parallel; report in the original order. A
# case whose numbered result equals its base proves nothing.
entries = []
for stage, name, slot, value, extras in CASES:
    if stage + '.' + name not in SET_WORDS:
        entries.append(make_entry(stage, name, slot, value, extras, '--look-set'))
    entries.append(make_entry(stage, name, slot, value, extras, '--look-anim'))

unique = []
seen = set()
for entry in entries:
    for flags in entry[1:]:
        if flags not in seen:
            seen.add(flags); unique.append(flags)

results = {}
with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
    futures = {flags: pool.submit(render, list(flags)) for flags in unique}
    for flags in unique:
        results[flags] = futures[flags].result()

for label, named, numbered, base in entries:
    a, ea = results[named]
    b, eb = results[numbered]
    if a is None or b is None:
        parts = []
        if a is None: parts.append("named failed: " + ea)
        if b is None: parts.append("numbered failed: " + eb)
        report(label, False, '; '.join(parts)); continue
    if a != b:
        report(label, False, "last frames differ"); continue
    base_out, base_err = results[base]
    if base_out is None:
        report(label, False, 'base render failed: ' + base_err); continue
    report(label, b != base_out, 'no visible effect, proves nothing')

# 2) the eight must be visible: base settings on both sides, the result
#    differs from the base alone. Each base is rendered once.
def base_flags(stage, base):
    return ['--look-stack', stage] + (['--look-set'] + base if base else [])

base_cache = {}
def get_base(stage, base):
    k = (stage, tuple(base))
    if k not in base_cache:
        base_cache[k] = render(base_flags(stage, base))
    return base_cache[k]

VISIBLE = [
    ('scan', ['scan.intensity=0.9', 'scan.thickness=80'], 'scan.speed', '1.5'),
    ('scan', ['scan.intensity=0.9', 'scan.thickness=80'], 'scan.mode', '1'),
    ('scan', ['scan.intensity=0.9', 'scan.thickness=80', 'scan.mode=2'], 'scan.width', '0.6'),
    ('sparkle', ['sparkle.prob=0.5'], 'sparkle.pitch', '20'),
    ('sparkle', ['sparkle.prob=0.5'], 'sparkle.gain', '3'),
    ('rowtear', ['rowtear.duty=1'], 'rowtear.amount', '80'),
    ('radialblur', [], 'radialblur.amount', '40'),
    ('bands', ['bands.gain=1'], 'bands.slant', '1'),
]
for stage, base, key, value in VISIBLE:
    label = 'visible: %s=%s with %s' % (key, value, ' '.join(base) if base else 'no base')
    b, eb = get_base(stage, base)
    if b is None:
        report(label, False, 'base render failed: ' + eb); continue
    out, eo = render(base_flags(stage, base + ['%s=%s' % (key, value)]))
    if out is None:
        report(label, False, 'render failed: ' + eo); continue
    report(label, out != b, 'last frame identical to the base alone')

# 3) refused, with a message naming the setting, by both flags.
BAD = [
    ('pulse', 'pulse.speed', '1'),
    ('exposure', 'exposure.radius', '1'),
    ('glow', 'glow.pitch_px', '1'),
    ('ccball', 'ccball.nonsense', '1'),
    ('ccball', 'ccball.p28', '1'),
]
for stage, key, value in BAD:
    for flag, spec in (('--look-set', '%s=%s' % (key, value)),
                       ('--look-anim', '%s=0:%s' % (key, value))):
        p = subprocess.run([BIN, '-w', str(W), '-h', str(H), '--fps', '30',
                            '--look-stack', stage, flag, spec],
                           input=DATA, capture_output=True)
        err = p.stderr.decode(errors='replace').strip()[:500]
        if p.returncode == 0:
            report('%s refuses %s' % (flag, key), False, 'accepted')
        else:
            report('%s refuses %s' % (flag, key), key in err,
                   'refused without naming it: ' + err)

sys.exit(0 if ok else 1)
EOF
exit $fail
