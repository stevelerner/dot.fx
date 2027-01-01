#!/bin/bash
# tests/options.sh: the command line says no to wrong input, and reads optional
# values right. Small made-up frames, no video. BIN=... tests another build.
set -u
. "$(dirname "$0")/lib.sh"
[ -n "${BIN:-}" ] || { build || exit 1; BIN="$ROOT/dotpipe/dotpipe"; }

python3 -I - "$BIN" <<'EOF'
import subprocess, sys
BIN = sys.argv[1]
W, H = 96, 64
ONE = bytes((x * 5 + y * 3 + c * 60) % 256 for y in range(H) for x in range(W) for c in range(3))
TWO = ONE + bytes(255 - b for b in ONE)
fails = 0

def run(args, data=TWO, size=(W, H)):
    head = ['-w', str(size[0]), '-h', str(size[1])] if size else []
    p = subprocess.run([BIN, *head, *args], input=data, capture_output=True, timeout=60)
    return p.returncode, p.stdout, p.stderr.decode(errors='replace')

def check(name, good, why=''):
    global fails
    print(('PASS: ' if good else 'FAIL: ') + name + ('' if good else '  [' + why[:160].strip() + ']'))
    fails += not good

def refused(line, word='', size=(W, H), data=TWO):
    """Exit 1 with a 'dotpipe:' message holding `word`, and nothing on stdout."""
    args = line if isinstance(line, list) else line.split()
    rc, out, err = run(args, data, size)
    check('refused: ' + repr(' '.join(args)),
          rc == 1 and err.startswith('dotpipe: ') and word in err and not out, f'exit {rc}, {len(out)} bytes, {err}')

def same(a, b, want=True):
    ra, rb = run(a.split()), run(b.split())
    good = ra[0] == rb[0] == 0 and len(ra[1]) == len(TWO) and (ra[1] == rb[1]) == want
    check(('same: ' if want else 'differ: ') + f'{a!r} and {b!r}', good, ra[2] + rb[2])

# optional values stop at the next flag
same('--barrel 0.15 --vignette 0.7', '--barrel 0.15 0 --vignette 0.7')
same('--barrel 0.6 .5', '--barrel 0.6 0.5')
same('--bloom 1.0 --vignette 0.7', '--bloom 1.0 0.10 16 --vignette 0.7')
same('--bloom 1.0 0.3 --vignette 0.7', '--bloom 1.0 0.3 16 --vignette 0.7')
same('--bloom 1.0 0.3', '--bloom 1.0 0.3 16')
same('--bleed 4 --vignette 0.7', '--bleed 4 1.0 --vignette 0.7')
# the bleed amount is a fraction
same('--bleed 8 0.5', '--bleed 4 1.0')
same('--bleed 8 0.5', '--bleed 8 0', want=False)
same('--wow 4 --vignette 0.7', '--wow 4 90 --vignette 0.7')
same('--overscan 20 --vignette 0.7', '--overscan 20 8 --vignette 0.7')

# an effect may be given once (each has one set of values)
for e in ('--scanlines 0.5 3 0', '--mask grille 0.5 3', '--bleed 4', '--lumar 1 4', '--barrel 0.2',
          '--bloom 1', '--vignette 0.5', '--overscan 9', '--rainbow 1 48 16', '--wow 4'):
    refused(e + ' ' + e, e.split()[0])

# numbers must be whole, finite numbers and nothing else
BAD = ('abc', '', '3x', ' 3', '3 ', '3\n', 'nan', 'inf', '-inf', '1e999', '0x10', '٣', '-', '1,5')
for b in BAD:
    refused(['--vignette', b], '--vignette')
for args in (['--scanlines', 'x', '3', '0'], ['--scanlines', '1', 'x', '0'], ['--scanlines', '1', '3', 'x'],
             ['--mask', 'grille', 'x', '3'], ['--mask', 'grille', '1', 'x'], ['--bleed', 'x'], ['--lumar', 'x', '4'],
             ['--lumar', '1', 'x'], ['--barrel', 'x'], ['--bloom', 'x'], ['--overscan', 'x'],
             ['--rainbow', 'x', '48', '16'], ['--rainbow', '1', 'x', '16'], ['--rainbow', '1', '48', 'x'], ['--wow', 'x'],
             # pixel and frame counts are whole numbers
             ['--scanlines', '1', '3.5', '0'], ['--mask', 'grille', '1', '2.5'], ['--bleed', '4.5'],
             ['--bloom', '1', '0.1', '2.5'], ['--overscan', '9', '2.5'], ['--wow', '4', '2.5'],
             ['--wow', '99999999999']):
    refused(args, args[0])
refused(['--barrel', '0.2', '3x'])
refused(['--vignette'], '--vignette')
refused(['--nosuch'], 'nosuch')

# size and frame rate
for b in ('abc', '9x6', '0', '-5', '12.5', '20000', ''):
    refused(['-w', b, '-h', '64'], '-w', size=None)
    refused(['-w', '96', '-h', b], '-h', size=None)
for b in ('abc', '', '0', '0.5', '-30', 'nan', 'inf', '30/0', '0/0', '30/x', 'x/1', '30/', '/1', '30/1/1', '1001', '30 '):
    refused(['--fps', b], '--fps')
same('--fps 30000/1001 --wow 4', '--fps 29.97002997 --wow 4')
same('--fps 25 --wow 4', '--fps 25/1 --wow 4')

# input that stops in the middle of a frame is an error; whole frames before it are kept
rc, out, err = run([], TWO[:-100])
check('cut-off last frame is an error', rc == 1 and out == ONE and err.startswith('dotpipe: '), f'{rc} {len(out)} {err}')
rc, out, err = run([], TWO)
check('whole frames end cleanly', rc == 0 and out == TWO, err)
rc, out, err = run([], b'')
check('no frames ends cleanly', rc == 0 and out == b'', err)

# looks
refused('--look T2 --look T1', '--look')
refused('--look T2 --look-stack glow', '--look')
refused('--look-stack glow --look T2', '--look')
refused('--look-set glow.intensity=1', '--look-set')
refused('--look-anim glow.intensity=1', '--look-anim')
refused('--look T2 --look-anim', '--look-anim')
refused('--look T2 --look-anim --vignette 0.5', '--look-anim')
for v in ('abc', '', 'nan', 'inf', '1e999', '3x', '0x10', '3 ', '1' * 40):
    refused(['--look', 'T2', '--look-set', 'glow.intensity=' + v], 'glow.intensity')
    refused(['--look', 'T2', '--look-anim', 'glow.intensity=' + v], 'glow.intensity')
    refused(['--look', 'T2', '--look-glow', v], '--look-glow')
refused('--look T2 --look-set curves.blue_off=abc', 'curves.blue_off')
refused('--look T2 --look-set curves.i0=abc', 'curves.i0')
for s in ('ccball.property=foo', 'ccball.property=5', 'ccball.coloring=foo', 'ccball.coloring=2'):
    refused('--look T2 --look-set ' + s, s.split('=')[0])
refused('--look PFX-transition --look-set composite.mode=foo', 'composite.mode')
refused('--look T6diffuse --look-set diffuse.palette=blue', 'diffuse.palette')
for a, b in (('property=saturation', 'property=1'), ('property=r', 'property=2'), ('property=g', 'property=3'),
             ('property=b', 'property=4'), ('property=brightness', 'property=0'), ('coloring=medium', 'coloring=1'),
             ('coloring=crisp', 'coloring=0')):
    same('--look T2 --look-set ccball.' + a, '--look T2 --look-set ccball.' + b)
same('--look T2 --look-set ccball.property=1', '--look T2', want=False)
same('--look T2 --look-set ccball.coloring=1', '--look T2', want=False)
same('--look-stack exposure,composite --look-set composite.mode=add composite.opacity=0.5',
     '--look-stack exposure,composite --look-set composite.mode=1 composite.opacity=0.5')
same('--look-stack exposure,composite --look-set composite.mode=normal', '--look-stack exposure,composite --look-set composite.mode=0')

# animations: the stage and setting must exist, and the keyframes must make sense
for s in ('nosuch.key=3', 'glow.nosuch=3', 'glow#9.intensity=3', 'glow#x.intensity=3', 'matte.level=0.5',
          'glow.intensity=5:1,5:2', 'glow.intensity=10:1,5:2', 'glow.intensity=x:1', 'glow.intensity=1.5:1',
          'glow.intensity=-1:1', 'glow.intensity=0:abc', 'glow.intensity=0:', 'glow.intensity=0:1:bounce',
          'glow.intensity=1,2', 'glow.intensity=wiggle(1,2)', 'glow.intensity=wiggle(1,2,3', 'glow.intensity=wiggle(1,2,3)x',
          'glow.intensity=wiggle(nan,2,3)', 'glow.intensity=wiggle(1,inf,3)', 'glow.intensity=posterize(0,wiggle(1,2,3))',
          'glow.intensity=posterize(x,wiggle(1,2,3))', 'glow.intensity=posterize(6,wiggle(1,2,3)',
          'glow.intensity=posterize(6,wiggle(1,2,3))x', 'glow.intensity=posterize(6):0:abc',
          'glow.intensity=' + ','.join(f'{i}:1' for i in range(129))):
    refused('--look T2 --look-anim ' + s, '--look-anim')
refused('--look T2 --look-set glow#x.intensity=3', '--look-set')
refused('--look T2 --look-set glow#0.intensity=3', '--look-set')
for s in ('glow.intensity=0.5', 'glow#2.intensity=0:0.5,1:2', 'glow.intensity=0:0.5:hold,1:2:linear',
          'glow.intensity=wiggle(1,0.5,3)', 'glow.intensity=posterize(6,wiggle(1,0.5,3))',
          'glow.intensity=posterize(6):0:1,20:2', 'glow.intensity=' + ','.join(f'{i}:1.5' for i in range(128))):
    rc, out, err = run(['--look', 'T2', '--look-anim', s])
    check('accepted: ' + s[:60], rc == 0 and len(out) == len(TWO), err)
same('--look-anim glow.intensity=0.5 --look T2', '--look T2 --look-set glow.intensity=0.5')
same('--look-set glow.intensity=0.5 --look T2', '--look T2 --look-set glow.intensity=0.5')

print(f'options: {fails} failed')
sys.exit(1 if fails else 0)
EOF
