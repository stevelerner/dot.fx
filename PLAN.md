# dot.fx plan

Glimmer writes the code, Claude plans, writes checks, reviews and commits, the user picks looks and pushes. How a step is run:
`WORKFLOW.md` in the navigator repo, `ai-setup/delegate`. Finished plans are in git history.

**Now:** nothing in progress. The repo is built around the four looks with light trails. Compared with the commercial Particle FX reels on 2026-12-31: scripts and settings are in
`../plans/dot.fx-particlefx/ref/compare-2026-12-31/`.

## Rules for Glimmer

1. One step per session. Run its check, paste the raw output, stop.
2. Change only the files the step names, and `tests/` only when it says so.
3. Do not read `core/metal_fx.metal`, `core/metal_fx.m`, `dotpipe/dotpipe.c` or `dotpipe/look_presets.c` whole. Search, then read
   around the hit.
4. Shaders are in `core/*.metal`, stored in the program at build time. `core/look_params.h` is put in front of
   `core/metal_fx.metal`, so its names work there.
5. Do not change existing kernels, presets or saved hashes. A new setting is off by default, and off gives the same bytes.
   It needs a constant in `core/look_params.h`, a row in the table in `dotpipe/dotpipe.c` and a line in `tests/look-params.sh`.
6. Build with `make -B`. Do not commit, push or switch branches.
7. Still failing after two fixes: stop and paste the output.

## Checks before a commit

| Check | What it proves |
|---|---|
| `tests/golden.sh` | every saved look is unchanged, byte for byte. Never run it with `--update` to get past a failure |
| `tests/options.sh` | wrong command lines are refused |
| `tests/look-*.sh`, `tests/look-params.sh`, `tests/subject.sh`, `tests/preview.sh` | each look feature |
| `tests/sanitize.sh` | no memory errors |
| `tests/parity.sh all small` | the vintage effects match the old program in `../dotfx-cpu-ref` (never edit that folder) |

The tests need numpy: `python3 -m venv /tmp/dotfx-venv && /tmp/dotfx-venv/bin/pip install numpy`, again after each restart.

## Decisions to keep

- **Main examples (2026-12-31):** Fine dots, Fine lines, Shimmer and Glowing person, all with light trails, on the model, car, dog and two
  people. `run-scripts-dotpipe/four-looks.sh` makes the videos: `-q 28` (model `-q 32`), and `-g 0.25` for dog and two people.
- **The glow is the look.** Do not trade it for a clearer picture. On bright videos `-g 0.25` is right for Shimmer, Soft
  shimmer and Fine lines; the model keeps full glow.
- **Do not raise the 0.07** in `wiggle(10,0.07,131)` (shimmer flicker). Fast, strong flashing can trigger seizures.
- **Fine lines stay at 2 px** (4 px at 1440 wide): 1.8 did not fit the pixels and made moiré.
- **Turned down, do not build again:** dots that stick to the person, finer dots on the face (`ccball.detail`), depth from the
  body (`ccball.body`), drifting particles, zoom blur in `PFX-transition`.
- **Auto brightness** is on with `--look`, off with `--look-stack`. It leaves dark video alone (middle brightness up to 0.18, works
  fully from 0.30), because the looks were tuned on the dark model clip and full levelling blew it out.
- **Light trails** (`--look-trails`, off by default, approved 2026-12-31): after the look and only on the finished picture, never on
  the look behind, because there is one trail memory. Still areas must stay untouched.
- **Colours** (`--look-color`, 2026-12-31): the very last stage, after the trails. It sets one hue for every pixel, so blue is the same blue
  in every look. Grey uses the largest channel, not the luminance, because that keeps the glow bright.
- **Also turned down (2026-12-31):** the ice look (black, blue, white-hot, torn edges) and ropes. Fine dots in green won both times.
- **Removed:** dot.gate, dot.portal, spacengrave, `--glitch`, `--vapor`, swarm. Commit 078db0d still has them.

## Later, only if the user asks

- **Flashes on the beat:** pulse with the music, with a limit on how fast and how hard.
- **Steadier face finding:** giving Apple's Vision IOSurface buffers in `core/matte.m` made the face wobble a little less. It shifts
  the dots looks slightly, so it needs new hashes and the user's eyes.

## Good to know

- The dots looks use Apple's face finder. A macOS update may shift them and break their hashes: compare by eye first.
- Vision's optical flow: revision 1 is right, revision 2 reads about a third of the true movement.
- To compare variants: `tools/probe4s.sh`, 4 seconds each, one letter per variant. It keeps full colour because 4:2:0 spoils thin dots.
- A glow layer with a small radius (up to 8 px after scaling to the width) skips its `threshold`. Every approved look was tuned
  that way, so fixing it would change them all.
- Use `-fps_mode passthrough` in ffmpeg, not `-vsync`.
