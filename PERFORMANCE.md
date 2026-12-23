# Performance — Metal vs reference build (measured 2026-12-23)

Metal in this repo against the reference build in `../dotfx-cpu-ref`
(the pre-port program, kept outside the repo; never edit it). One input,
one pass each, nothing else running.

## Machine
Apple M4 Pro, macOS 27.2.1, Homebrew ffmpeg 9.1.

## Method
- Per-effect pipeline: `ffmpeg -filter_threads 1 -i inputvideos/model.mp4
  [-vf <stage-1 filter>] -f rawvideo -pix_fmt rgb24 - | ./dotpipe/dotpipe
  -w 720 -h 1280 --fps 30 --<fx> ... | ffmpeg -f rawvideo ... -i - -f null -`
  — decode + effect only, no encode. Reference runs use
  `RETROFX_BACKEND=cpu` on `../dotfx-cpu-ref/dotpipe/dotpipe`; Metal runs
  use `RETROFX_BACKEND=metal` on this repo's `dotpipe/dotpipe`.
- Params: the `tests/recipes.txt` recipes where one exists, defaults
  otherwise. Stage-1 filters match those recipes.
- Wall-clock, single pass, runs sequential. Metal compiles its kernels on
  first frame of each process; that one-time cost is inside every Metal
  number below.
- Input: `inputvideos/model.mp4`, 720×1280 @ 30, 274 frames (9.1 s).
  `jimbots.mp4` is no longer present, so no 1080p numbers are reported.

## Pipeline throughput — `model.mp4` (720×1280, 274 frames)

| Effect | Reference (s) | Metal (s) | Metal win | Metal fps |
|---|---|---|---|---|
| `vintage` (10-effect stack) | 18.71 | 3.01 | **6.2×** | 91.0 |
| `dot.gate` (28 8 10, gamma 2.0) | 3.28 | 3.44 | 0.96× | 79.7 |
| `dot.portal` (recipe, gamma 2.0) | 1.49 | 2.69 | 0.55× | 101.9 |
| `spacengrave` (recipe, gamma 1.5) | 2.08 | 3.20 | 0.65× | 85.6 |
| `spacengrave` + `vapor` (recipe, gamma 1.5) | 17.27 | 3.33 | **5.2×** | 82.3 |
| `swarm` (12 40 0 25 0, gamma 1.5) | 9.46 | 10.08 | 0.94× | 27.2 |
| `glitch` (30) | 0.51 | 0.40 | 1.28× | 685.0 |
| `scanlines` (0.5 3 0) | 0.41 | 0.88 | 0.46× | 311.4 |

fps = input frames per second the pipeline sustains; ≥30 fps keeps up with
this input in real time. The `spacengrave` + `vapor` row uses `--vapor 2`,
so 548 frames are written from 274 input frames; its fps is input
frames/s.

## Reading the numbers
- The large wins are the stacked and streaming effects: the 10-effect
  vintage stack (6.2×) and `spacengrave` + `vapor` (5.2×), where the
  reference spends most of its time in per-frame work the Metal kernels
  parallelise.
- Single-effect rows at 720×1280 are all within about 2× either way and
  most Metal rows still clear 30 fps. At this geometry the pipeline is
  dominated by decode, piping and first-frame kernel compilation, not by
  the effect itself, so these rows measure overhead as much as kernels.
- `swarm` is the only row under real-time on Metal (27.2 fps vs 30) — it
  is a stateful simulation, not a per-pixel pass.
- These are wall-clock pipeline numbers from a single pass, not a
  correctness claim. The correctness gate is `tests/parity.sh` against
  the reference build.

## Reproduce
```sh
# per-effect, reference then Metal (dotgate):
ffmpeg -hide_banner -y -filter_threads 1 -i inputvideos/model.mp4 \
  -vf eq=gamma=2.0 -f rawvideo -pix_fmt rgb24 - \
  | RETROFX_BACKEND=cpu ../dotfx-cpu-ref/dotpipe/dotpipe -w 720 -h 1280 --fps 30 --dotgate 28 8 10 \
  | ffmpeg -hide_banner -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - -f null -
# repeat with RETROFX_BACKEND=metal ./dotpipe/dotpipe
# end-to-end recipes:
time sh run-scripts-dotpipe/model-vintage-metal.sh
```
