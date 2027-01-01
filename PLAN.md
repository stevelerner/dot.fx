# dot.fx plan

Glimmer writes the code, Claude plans, writes checks, reviews and commits, the user picks looks and pushes. How a step is run:
`WORKFLOW.md` in the navigator repo, `ai-setup/delegate`. Finished plans are in git history.

**Now:** compared with the commercial Particle FX reels and tutorials (2026-12-31); the user is choosing from the trials below.

## Trials from the comparison

Measured on their own before/after footage. They have true black (22% of the picture; Fine lines 9%, Fine dots 1%), white-hot
centres, torn edges and flowing ropes. We have readable faces, and a person in one look with the scene in another.
Settings and scripts: `../plans/dot.fx-particlefx/ref/compare-2026-12-31/`. Clips: `outputvideos/compare/`.
Nothing here is approved yet. Write a Glimmer step only for what the user picks.

| Trial | What it is | Needs |
|---|---|---|
| 1 Auto brightness | levels each video before the look, so bright ones do not wash out | new code: measure, ease slowly (no pumping), off by default |
| 2 Ice | black, deep blue, cyan, white-hot; sharp torn edges | preset only (`ice2` in `own2.py`); also green and violet |
| 3 Ropes | rows that flow over the body, after tutorial 1 | preset only (`rope2`) |
| 4 Two layers | glowing ice subject over dot strings | preset (`duo2`); the strings need a matching colour |

Trials 2 to 4 were tuned with trial 1 switched on (simulated in ffmpeg), so decide trial 1 first.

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

- **Main examples:** Fine lines, Fine dots, Shimmer, Soft shimmer.
- **The glow is the look.** Do not trade it for a clearer picture. On bright videos `-g 0.25` is right for Shimmer, Soft
  shimmer and Fine lines; the model keeps full glow.
- **Do not raise the 0.07** in `wiggle(10,0.07,131)` (shimmer flicker). Fast, strong flashing can trigger seizures.
- **Fine lines stay at 2 px** (4 px at 1440 wide): 1.8 did not fit the pixels and made moiré.
- **Turned down, do not build again:** dots that stick to the person, finer dots on the face (`ccball.detail`), depth from the
  body (`ccball.body`), drifting particles, zoom blur in `PFX-transition`.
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
