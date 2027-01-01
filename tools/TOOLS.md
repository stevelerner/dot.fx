# TOOLS

Metal only, Apple silicon (M1 or later), arm64. Every effect is a Metal
kernel; `RETROFX_BACKEND=cpu` or `dual` exits with "CPU backend removed".

Build: `make` makes `dotpipe/dotpipe`. `make clean` removes it.

## tools/

- `verify.sh <input> <flag> [params...]` — builds dotpipe, runs it twice on one frame or one second, PASS only if both exit 0 and the outputs are byte-identical.
- `preview.sh [-i input] [-s start] [-t seconds] <settings.txt>` — loops a short clip through dotpipe in a player window.
- `probe4s.sh <name> <filter|-> <flags...>` — a 4-second test render to `outputvideos/probe-<name>.mp4`.
- `readme-thumbs.sh` — remakes the README screenshots from frame 90 of `inputvideos/model.mp4`.
- `release-build.sh [version]` — builds an unsigned arm64 release binary and tarball in `dist/`.
- `mktestimg.c` — generates the test images in `testimgs/` (`make testimgs`).
- `rawdiff.c` — frame-by-frame comparator used by `tests/parity.sh`.

## tests/

- `golden.sh` — renders each stored look twice and checks both hashes match `tests/golden.sha256`.
- `options.sh` — wrong command lines are refused, and optional values use their defaults.
- `look-*.sh` — Metal look stages and `--look-anim`, measured with Python and numpy.
- `look-params.sh` — every `--look-set` / `--look-anim` setting name, its slot, and bad names refused.
- `subject.sh` — `--subject person|any` cutout.
- `preview.sh` — `tools/preview.sh` with a fake player, no window.
- `sanitize.sh` — runs every recipe flag set and every `--look` preset.
- `parity.sh <effect|all>` — compares Metal output with the reference build in `../dotfx-cpu-ref`.

## Install

- Xcode command line tools (Apple clang).
- ffmpeg.
- ImageMagick (`magick`) for `readme-thumbs.sh` only.
- Python with numpy for the look tests:

  ```sh
  python3 -m venv /tmp/dotfx-venv
  /tmp/dotfx-venv/bin/pip install numpy
  ```

## Add a setting to an effect

1. Add the field to the effect params struct.
2. Use it in the Metal kernel.
3. Parse the value in `dotpipe/dotpipe.c`.
4. Add it to `PARAMETERS.md`.
5. Add or extend a test in `tests/`.

## Check a math change

1. Run `tools/verify.sh` for the effect; it builds dotpipe first.
2. Run `tests/golden.sh`.
3. Run `tests/parity.sh <effect>`.
4. Never loosen a hash or tolerance to make a change pass. Report the mismatch and stop.
