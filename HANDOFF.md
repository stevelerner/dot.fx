# HANDOFF.md — dot.fx, Metal only (2026-12-24)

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
## Next action: `plan/reference-looks.md` with Glimmer

Start with step A1. The step list and the prompt to paste are in `plan/README.md`, "What to run next". Glimmer
executes, the user runs it by hand, Claude reviews. Nothing in that plan has been run yet.

Do sections 1 and 2 below first. Sections 3 and 4 use `halftone.md`, a later plan, as the example; section 4's golden
comparison also applies after step B3 of `reference-looks.md`.

### 1. Set up the computer (user, once)

The computer that builds and tests must be an Apple silicon Mac: every effect
needs Metal. Glimmer itself can run elsewhere, such as over the network.

```sh
xcode-select --install          # skip if already installed
brew install ffmpeg-full && brew link --overwrite --force ffmpeg-full
git clone https://github.com/stevelerner/dot.fx && cd dot.fx
git switch -c reference-looks
python3 -m venv /tmp/dotfx-venv && /tmp/dotfx-venv/bin/pip install numpy
ls /opt/homebrew/bin/ffmpeg plan/reference-looks.md inputvideos/model.mp4
```

`ls` must list all three. `/tmp` is cleared on reboot; rerun the `venv` line then.

### 2. Record a baseline before any edit (user, once, about 4 minutes)

```sh
make && bash tests/look-03.sh | tail -1 && bash tests/look-07.sh | tail -1
bash tests/golden.sh | sort > ~/dotfx-golden-before.txt; tail -1 ~/dotfx-golden-before.txt
```

- `golden: 153 of 153 match`: good.
- Fewer: this Mac's GPU, macOS or ffmpeg gives slightly different bytes. That
  is not a bug in the plan. Keep the file, never run `golden.sh --update`, and
  judge step 3 by the comparison below.

### 3. Later, for halftone: run Glimmer, one step per session

Start from a new branch: `git switch -c halftone`.

Prompt, changing the number each time:

> Read AGENTS.md and plan/halftone.md. Do step 1 only. Follow the plan exactly.
> Run the step's check, paste its raw output, then stop.

After each step, compare the output with what the plan expects, then commit:
`git commit -am "halftone step 1"`. If it is stuck after two fixes, stop and
bring Claude the output and `git diff`.

### 4. Compare golden (after `reference-looks.md` B3, or `halftone.md` step 3)

```sh
bash tests/golden.sh | sort > ~/dotfx-golden-after.txt
diff ~/dotfx-golden-before.txt ~/dotfx-golden-after.txt && echo UNCHANGED
```

`UNCHANGED` is the pass. Any difference means an existing look moved: stop.
Then push the branch (`git push -u origin <branch>`) and ask Claude to review `git diff main...<branch> -- core dotpipe`.
Render the plan's clips (B4, or halftone step 4) after the review.
