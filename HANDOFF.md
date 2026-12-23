# HANDOFF.md — dot.fx, Metal only (2026-12-23, branch `metal-only`)

Metal only: every effect runs as a Metal kernel. Apple silicon (M1 or
later), arm64, `-mmacosx-version-min=14.0`. `RETROFX_BACKEND` unset or
`metal` works; `cpu`/`dual` exit with "CPU backend removed".

## Approved looks (all on `model.mp4` unless noted)

| Look | Recipe | Stage-1 lift | Script |
|---|---|---|---|
| dot.portal T (approved 09-27) | `--dotportal 18 70 5 100 100 800 100 360 360 100` | `eq=gamma=2.0` | `run-scripts-dotpipe/model-gamma-dotportal-metal.sh` |
| dot.portal T, inverted first (not yet eyeball-approved) | same | `eq=gamma=2.0,negate` | `run-scripts-dotpipe/model-gamma-dotportal-invert-metal.sh` |
| dot.spacengrave (approved 09-23) | `--spacengrave 5 85 80 68 200 78 360 100 5` | `eq=gamma=1.5` | `run-scripts-dotpipe/model-gamma-spacengrave-metal.sh` |
| spacengrave, inverted first ("amazing", approved 09-27) | same | `eq=gamma=1.5,negate` | `run-scripts-dotpipe/model-gamma-spacengrave-invert-metal.sh` |
| spacengrave + vapor comet, half speed (approved 09-27) | + `--vapor 2 95 60 90` | `eq=gamma=1.5` | `run-scripts-dotpipe/model-gamma-spacengrave-vapor-metal.sh` |
| spacengrave contour + density (Step 5 pick) | `--spacengrave 5 55 80 68 200 78 360 100 5 0 80 40` | `eq=gamma=1.5` | `run-scripts-dotpipe/model-gamma-spacengrave-contour-metal.sh` |
| dot.portal long dash (Step 6 pick) | `--dotportal 18 70 5 100 100 800 100 360 360 100 1 500` | `eq=gamma=2.0` | `run-scripts-dotpipe/model-gamma-dotportal-dash-metal.sh` |
| dot.portal stipple (Step 8b) | `--dotportal 18 70 5 100 100 800 100 360 360 100 0 0 1` | `eq=gamma=2.0` | `run-scripts-dotpipe/model-gamma-dotportal-stipple-metal.sh` |
| dot.portal depth layers (Step 9) | `--dotportal 18 70 5 100 100 800 100 360 360 100 0 0 0 50 8` | `eq=gamma=2.0` | `run-scripts-dotpipe/model-gamma-dotportal-depth-metal.sh` |
| swarm (Step 10) | `--swarm 12 40 30 25 1` | `eq=gamma=1.5` | `run-scripts-dotpipe/model-gamma-swarm-metal.sh` |
| vintage stack (10-effect chain) | — | — | `run-scripts-dotpipe/model-vintage-metal.sh` |

Run scripts take `[-i input] [-o output]` — reuse them for other footage.
## Knobs that matter

- **dot.portal** (15 values: size fill gate halftone relief level glow color
  color2 crisp shape aspect layout depth split): `fill` brightness lever;
  `level` caps ~200; white (360) = max luminance; `gate` ≤ 5–8 on model.mp4
  (30 = black); `relief`+`crisp` bend dots. Shape 0 round / 1 dash / 2 ring /
  3 cross; `aspect` 100–500 (0 = 300); layout 0 grid / 1 stipple; depth 0–100.
- **dot.spacengrave** (12 values): Step 5 pick `fill 55`, `texture 0`,
  `contour 80`, `density 40`; `texture` no-op at `fill 85`.
- **--vapor** (last; `slow decay faint streak [dir]`): trail only where ink
  advanced horizontally. Approved `2 95 60 90` on spacengrave; portal+vapor rejected.
- **--swarm** (`pitch life drift birth shape [cap]`): particles born on
  subject; `pitch < 4` rejected; `SWARM_DEBUG=1` per frame.
## Tuning loop

1. 4-sec probe: `ffmpeg -t 4` + stage-1 lift → `./dotpipe/dotpipe` →
   `libx264 crf 20 -pix_fmt yuv444p` (4:2:0 mangles thin dots), one letter
   per variant; `tools/probe4s.sh` does this.
2. User watches the mp4s and names the winner.
3. Lock the winner into the run script, verify full-length
   (frame count = source × slow), prune losing samples on request.

## Pitfalls

- "Metal unavailable/failed" = effect did not run: failure, not fallback.
  `ffmpeg`/`ffprobe` live in `/opt/homebrew/bin`.
- Use `-fps_mode passthrough` / `vfr`, not `-vsync`.
- Effect-math change: edit the Metal kernel, reverify with `tools/verify.sh`,
  keep `dial 0 = byte-identical`, then `tests/golden.sh` +
  `tests/parity.sh <effect>` against `../dotfx-cpu-ref` (never edit it).
- `--vapor` parsing in `dotpipe/dotpipe.c`, kernels in `core/fx_stream.m`;
  RGB24 stride `w*3`.
## Next action

Batch 12 clean-clone verification + review clips (vintage, swarm,
engrave+vapor, dotgate, dotportal), per PLAN.md batch 12. Not pushed.
