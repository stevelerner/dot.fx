# TOOLS.md — tool inventory + environment requirements

Everything in this repo that exists to build, verify, or render: what it is,
how to run it, and what must be installed for the project to keep going.
Read this when starting from scratch or when the environment misbehaves.

Metal only, Apple silicon (M1 or later), arm64. Every effect runs as a
Metal kernel; `RETROFX_BACKEND` unset or `metal` works, anything else
exits with "CPU backend removed".

## tools/ — C test harnesses and ffmpeg wrappers

### `f0r_host` (archived: `archive/frei0r/f0r_host`)
Minimal frei0r host for the archived plugin method: dlopens a plugin dylib
and exercises the `f0r_*` ABI directly, no ffmpeg. Modes:
`apply | identity | roundtrip | determinism`.

    archive/frei0r/f0r_host archive/frei0r/build/libretrofx_dotportal.dylib apply 64 64

- 64×64 RGBA gradient test frame.
- Per-plugin test vectors (off-values + in-domain roundtrip values) live in
  the source, kept in sync with `archive/frei0r/adapter/retrofx.c`.
- Tests by the **reported plugin name** — a mis-named dylib silently tests
  the wrong effect.
- The archived frei0r plugins stop building (the cores they used are
  deleted); this host remains for reference only.

### `checkmask` (`checkmask.c`)
Measures shadow-mask distribution on a flat white PPM: scans bands of
3×pitch columns, reports the pure-white fraction per band; spread ≤ 2 pts =
pass (exit 0/1).

    tools/checkmask testimgs/flat_white.ppm <pitch>

### `mktestimg.c`
Generates `bars.ppm` / `flat_white.ppm` / `gradient.ppm` into an outdir
(= `make testimgs`; copies already in `testimgs/`).

### `rawdiff.c` → `tools/rawdiff`
Frame-by-frame comparator for `tests/parity.sh`: reads the reference
build's output and the Metal output as streams and reports the worst
frame against the class limits in `tests/parity-cases.txt`
(A exact, B close, C swarm tolerances, D looks-the-same).

### `verify.sh`
One-command build + repeat-run check: builds `dotpipe/dotpipe` via
`build` from `tests/lib.sh` (direct `cc`, not `make`), decodes one frame
(still) or one second (video), runs dotpipe twice, and prints PASS only
if both runs exit 0, frame counts are complete, and the two outputs are
byte-identical.

    tools/verify.sh testimgs/bars.ppm --dotgate 28 8 10

### `release-build.sh`
Builds the arm64 `dist/dotpipe-<version>-macos-arm64{,.tar.gz}` via the
Makefile (arm64, `-mmacosx-version-min=14.0`). Unsigned, not published
by default.

### `fx.sh` (archived: `archive/frei0r/fx.sh`)
Named-param ffmpeg wrapper for the frei0r method: expands
`dotgate size=28 speed=8` into the positional frei0r form, sets
`FREI0R_PATH`, and passes encoder args through.

### `ffmpeg_test.sh` (archived: `archive/frei0r/ffmpeg_test.sh`)
End-to-end acceptance test for the frei0r method: renders a test clip
through each `archive/frei0r/build/libretrofx_*.dylib` and verifies ffmpeg
exits 0 and output frames differ from input. Needs an ffmpeg with the frei0r
filter (`brew install ffmpeg-full`).

### `gate_diag.py` (Python)
dot.spacengrave gate diagnosis: replicates the Otsu split
(minority-side subject flag) and the luma edge probe exactly
(float32, per-pixel), then reports per-region gate pass fractions
(whole / background top-200 / face / body), the split threshold, and the
ink levels a recipe would produce — plus the approved dot.portal frame for
overlap. Use it whenever the subject gate misfires (wrong region, face
excluded, background leaking ink).

### `measure_frame.py` (Python)
Measures any render frame: whole/background/face/body luma stats (mean,
frac >10/>60/>150, 8-band histogram) and the subject/bg luma ratio; pass a
second render (e.g. the approved dot.portal frame of the same instant) for
side-by-side numbers. This is where the acceptance numbers for "the pattern
IS the subject on black" come from (black background, bright sparse ink,
ratio ≥ 3×).

### `readme-thumbs.sh`
Remakes all 36 README screenshots (`docs/screenshots/model-*.jpg` +
`full-model-*.jpg`, frame 90 of `inputvideos/model.mp4`) with one run.

### `probe4s.sh`
4-second probe render: `IN=... BACKEND=metal tools/probe4s.sh <label> <filter|-> --<flags>...`
Writes a short mp4 to `outputvideos/` for eyeballing.

## looks/ — Metal `--look` reel recipes

`looks/table.sh` renders a sequence table (`seq-reel{1,2,3}.txt`) by piping
ffmpeg-decoded raw RGB24 through `dotpipe --look <T>` (Metal; ffmpeg
only decodes/encodes). The strobe column is an animated exposure in Metal. See
`looks/README.md`. Presets are defined in `dotpipe/dotpipe.c`; golden
image values in `tests/golden.sha256`.

## dotpipe/ — raw-pipe effect host (ffmpeg as codec only) — THE active method
`dotpipe/dotpipe` (gitignored; built by `make` / the Makefile rule).
Reads raw RGB24 frames (`w*h*3` bytes) from stdin, applies the selected
effects in CLI order as Metal kernels, writes to stdout, frame index
auto-increments (time effects animate). Effect kernels live in
`core/fx_crt.m`, `core/fx_vhs.m`, `core/fx_stream.m` (vapor, swarm) and
`core/metal_fx.m`; `core/matte.m` handles the `--look` matte.

    # single raw frame
    ./dotpipe/dotpipe -w 720 -h 1280 --dotgate 28 8 10 < in.raw > out.raw

    # full clip (any ffmpeg)
    ffmpeg -i in.mp4 -f rawvideo -pix_fmt rgb24 - \
      | ./dotpipe/dotpipe -w 1920 -h 1080 --spacengrave 5 85 80 68 200 78 360 100 5 \
      | ffmpeg -f rawvideo -pix_fmt rgb24 -s 1920x1080 -i - out.mp4

No effect flags = byte-identical passthrough.

## run-scripts-dotpipe/ — approved-look render recipes (not test tools)
Each script `cd`s to the repo root and renders at the source's native
geometry; spacengrave/3pane outputs use `yuv444p`, vintage `yuv420p`.
All take `[-i input] [-o output]` (3pane also `[-w 720] [-h 1280]`).

- `model-vintage-metal.sh` — the 10-effect CRT/VHS stack at locked levels
- `model-gamma-spacengrave-metal.sh`, `-contour-metal.sh`,
  `-invert-metal.sh`, `-vapor-metal.sh` — spacengrave variants
- `model-gamma-dotportal-metal.sh`, `-invert-`, `-dash-`, `-stipple-`,
  `-depth-` — dot.portal variants
- `model-gamma-swarm-metal.sh` — swarm particles on black
- `model-compare-3pane-metal.sh` — three-pane hstacked comparison
  (original | vintage | gamma + spacengrave)
- `model-reel{1,2,3}-looks.sh` — T-look reel sequences

The archived frei0r versions of the same recipes live in
`archive/frei0r/run-scripts/` (plus parked older ones in
`archive/frei0r/run-scripts/storage/`).

## Verification assets
- `testimgs/{bars,flat_white,gradient}.ppm` — generated test frames
  (see `mktestimg`).
- `tests/golden.sha256` + `tests/recipes.txt` — golden recipes and hashes.
- `tests/parity-cases.txt` — parity cases vs the reference build in
  `../dotfx-cpu-ref`.

## Environment — what must be installed to keep going
- **Apple silicon Mac (M1 or later) + Xcode Command Line Tools**
  (Apple clang). C99, `-Wall -Wextra -Werror`, arm64 only,
  `-mmacosx-version-min=14.0`; allowed deps: stdlib + Metal/Foundation
  (+ Vision/CoreVideo for `matte`).
- **Any ffmpeg** at `/opt/homebrew/bin/ffmpeg` (codec only for dotpipe;
  the frei0r filter — `brew install ffmpeg-full` — is needed only for the
  archived method in `archive/frei0r/`).
- **Python with numpy** for `tests/look-*.sh`: `find_python` in
  `tests/lib.sh` picks the first of `$DOTFX_PYTHON`,
  `/Volumes/external/code/repos/plans/dot.fx-particlefx/.venv/bin/python`,
  `/Volumes/external/code/.venv/bin/python`, `/tmp/dotfx-venv/bin/python`,
  `python3` that can `import numpy`, and fails loudly if none can.
  The `pillow` venv below is for numerical image diagnosis (measuring halos,
  coverage, dot brightness — do it at 4K against the 4K subject mask; 720p
  measurements lie). **scipy is NOT installed** — use ring-dilation distance
  instead of distance transforms.
- Note: `make` hangs on this volume — build single targets / direct `cc`
  (recipes below); the Makefile targets are the reference.

## Rebuild

Makefile targets (reference):

- `make` — `dotpipe/dotpipe`
- `make testimgs` — the mktestimg PPMs
- `make clean`
- archived frei0r plugins: `make -f archive/frei0r/Makefile <single-target>`

Direct `cc` (proven):

    cc -arch arm64 -mmacosx-version-min=14.0 -std=c99 -O2 -Wall -Wextra -Werror -Icore -o dotpipe/dotpipe \
       dotpipe/dotpipe.c core/metal_fx.m core/matte.m core/fx_common.m core/fx_crt.m core/fx_vhs.m core/fx_stream.m \
       -lm -framework Metal -framework Foundation -framework Vision -framework CoreVideo

Archived dylibs (one per effect via `-DRETROFX_EFFECT`): see
`archive/frei0r/Makefile`.

## Verification one-liners

    # narrowest dotpipe check (single raw frame through an effect):
    ./dotpipe/dotpipe -w 720 -h 1280 --dotgate 28 8 10 < in.raw > out.raw
    # build + repeat-run check:
    tools/verify.sh testimgs/bars.ppm --dotgate 28 8 10
    # golden + parity (full suites):
    tests/golden.sh
    tests/parity.sh all

## Playbooks

Recurring multi-step procedures, written down once so a prompt can reference
them by name instead of re-describing the steps each time.

### Add a new effect dial

1. Add the field to the params struct in `core/dot.h` (or the matching
   `crt.h`/`vhs.h`/`glitch.h`/`swarm.h`), with a one-line comment giving its range and
   what `0`/off means.
2. Implement the math in the Metal kernel (`core/fx_crt.m`,
   `core/fx_vhs.m`, `core/fx_stream.m`, or `core/metal_fx.m`) — keep the
   effect's existing `0 = off` / byte-identity convention if it has one.
3. Wire the CLI flag in `dotpipe/dotpipe.c`: extend that flag's arg count
   and default in its parse block, and the `<params>_t p = {...}` literal
   that builds it.
4. Update the flag's usage line in `dotpipe.c`'s header comment and the
   parameter table in `PARAMETERS.md`.
5. `tools/verify.sh <test-image> <flag> <params...>` at the new dial's
   default and at least one off-default value, then `tests/golden.sh` and
   `tests/parity.sh <effect>`.

### Verify a math change

1. Build first — `tools/verify.sh` does this for you; standalone, use the
   direct-`cc` recipe above (`make` hangs on this volume).
2. Run `tools/verify.sh` for the changed effect against each of
   `testimgs/{bars,flat_white,gradient}.ppm` (three different sizes/content).
3. If the effect is time-varying (its math reads `frame`), a single still
   frame isn't enough — also render one of `run-scripts-dotpipe/*.sh`
   end to end and check the output is repeatable.
4. Run `tests/golden.sh` and `tests/parity.sh <effect>`; don't loosen a
   hash or tolerance to make a change pass — report the mismatch and stop.
