# dot.fx plan

The one file to follow. Glimmer writes all the code. Claude plans, runs Glimmer one step at a time, reviews and commits (how:
`WORKFLOW.md` in the navigator repo, `ai-setup/delegate`). The user picks looks and pushes.

**Now:** steps P1 and P2, the new look `PFX-glow-strings` (user said yes, 2026-12-31).

1. [Setup](#1-setup-user-once)
2. [Steps](#2-steps)
3. [Rules for Glimmer](#3-rules-for-glimmer)
4. [Current work](#4-current-work)
5. [Later plans](#5-later-plans)
6. [Reference](#6-reference)

---

## 1. Setup (user, once)

You need an Apple silicon Mac to build and test. Glimmer itself can run on another machine.

```sh
xcode-select --install          # skip if already installed
brew install ffmpeg-full && brew link --overwrite --force ffmpeg-full
git clone https://github.com/stevelerner/dot.fx && cd dot.fx    # or go to your copy and run: git pull
git switch reference-looks
python3 -m venv /tmp/dotfx-venv && /tmp/dotfx-venv/bin/pip install numpy
ls /opt/homebrew/bin/ffmpeg PLAN.md inputvideos/model.mp4
```

`ls` must list all three. `/tmp` is cleared on reboot; rerun the `venv` line then.

**Record a baseline before any code changes** (about 4 minutes):

```sh
make -B && bash tests/look-03.sh | tail -1 && bash tests/look-07.sh | tail -1
mkdir -p outputvideos/night
bash tests/golden.sh | sort > outputvideos/night/golden-before.txt; grep '^golden:' outputvideos/night/golden-before.txt
```

`golden: 165 of 165 match` is ideal. Fewer means this Mac gives slightly different bytes, which is fine: later checks
compare against this file. Never run `golden.sh --update`.

---

## 2. Steps

One new Glimmer session per step. Paste this from the repo folder, changing only the step:

> Read AGENTS.md and PLAN.md. Do step S1 only. Follow the plan exactly. Run the step's check, paste its raw output,
> then stop.

| Step | Glimmer does | Then you |
|---|---|---|
| P1 | the look: glowing dots on the person, dim strings behind | judge one clip |
| P2 | lock it in: saved results, README, thumbnail | - |

- **Commit** after each good coding step: `git add core dotpipe tests tools looks run-scripts-dotpipe README.md Makefile .gitignore && git commit -m "S1"`. Don't use
  `git commit -am`: it leaves out new files, such as the new test.
- **Push for review:** `git push -u origin reference-looks`. Claude reviews
  `git diff main...reference-looks -- core dotpipe tests`.
- **Stuck** after two fixes: stop, and bring Claude the output and `git diff`.

### Overnight run

Glimmer works through the queue below without waiting for you. It commits to the branch, never pushes, and leaves a log
and clips for the morning. Nothing in the queue needs your picks. It worked on 2026-12-31: 28 items in about 50 minutes.

#### Before bed (user)

1. Finish section 1, on the branch `reference-looks`. `git status` must be clean.
2. **Zed must know Glimmer.** Follow "Mac client checklist" in the `ai` repo, `ai-setup/harnesses/zed/README.md`. The
   Mac must be on the home network. Stop ComfyUI on `navigator`, and leave that machine on.
3. **Zed must not ask permission.** Merge this into the `agent` block of Zed's `settings.json`. It lets the agent run
   commands without asking, so remove `tool_permissions` again in the morning.

   ```json
   "auto_compact": { "enabled": true, "threshold": "75%" },
   "tool_permissions": {
     "default": "allow",
     "tools": {
       "terminal": {
         "default": "allow",
         "always_deny": [
           { "pattern": "git\\s+push" },
           { "pattern": "git\\s+reset" },
           { "pattern": "git\\s+clean" },
           { "pattern": "\\bsudo\\b" },
           { "pattern": "golden\\.sh\\s+--update" }
         ]
       }
     }
   }
   ```

4. **Keep the Mac awake.** Plug it in, leave the lid open, and run `caffeinate -dims` in a separate Terminal window.
5. **Rehearse for about 15 minutes.** Open the repo in Zed, start a new thread with Glimmer, and paste the prompt below.
   Watch it finish T1 and start T2 with no permission question. If it asks for something, fix that setting first.
6. **Queue follow-ups.** While it works, queue this message about ten times, in case it ends its turn early:
   `Continue the overnight run from the log. If the log says FINISHED, reply "done" and do nothing.`
   Check in the rehearsal that a queued message is sent by itself when a turn ends.

Prompt:

> Read AGENTS.md and PLAN.md. Do the overnight run in PLAN.md section 2, starting at the first queue item that is not in
> the log. Do not stop between items and do not ask me anything: I am asleep.

#### Rules for the night (Glimmer)

These replace every "STOP", "pause", "wait" and "do not commit" rule in `AGENTS.md` and this file, for this run
only. All other rules stay.

1. **Work down the queue in order.** When an item is done or given up, start the next one at once. Never ask a question:
   take the safest reading of the plan and write it in the log.
2. **Log** in `outputvideos/night/log.md` (git ignores it). After each item add: item, time, `done`, `failed` or
   `skipped`, the commit, the last lines of the check's real output, and anything surprising. Never write `done` unless
   the check gave what the plan expects.
3. **Memory.** After a context compaction, or in a new thread, re-read this section and the log, then run `git status`.
4. **Commit** after each coding item that passes: `git add core dotpipe tests tools looks run-scripts-dotpipe README.md Makefile .gitignore`, then
   `git commit -m "night T1: slot names"`. Work only on `reference-looks`. Never push, switch branch or rewrite history.
5. **If a check still fails after two fixes,** give up on that item:
   - save the work: `git diff > outputvideos/night/T1-failed.patch`, and move any new files you made into
     `outputvideos/night/`;
   - put the code back: `git restore core dotpipe tests tools looks run-scripts-dotpipe README.md Makefile .gitignore`;
   - run `make -B`, log it as `failed`, skip the items that need it, and carry on.
6. **Stop the whole run** only if Metal is unavailable, `make -B` fails on committed code, the disk is nearly full, or an
   existing look changed and putting the code back does not fix it. Log why.
7. **Never** weaken a test, change a golden hash, raise a flashing value, or add work that is not in the queue.
8. **Looks are not yours to judge.** Render, check that files are valid, and leave the choice to the user.
9. At the end, write `FINISHED` and a summary of ten lines or fewer at the top of the log: what passed, what failed, what
   to watch first.

#### Queue

| Item | Do | Needs |
|---|---|---|
| | Empty. Claude fills this in when the user asks for a night run | |

#### In the morning (user)

1. Read the top of `outputvideos/night/log.md`, then watch the clips.
2. Remove `tool_permissions` from Zed's settings and stop `caffeinate`.
3. Push for review: `git push -u origin reference-looks`.
4. Tell Claude your picks and paste the log. Claude reviews every commit before anything goes to `main`.

---

## 3. Rules for Glimmer

1. Do one step per session. Run its check, paste the raw output, then STOP. (The overnight run in section 2 replaces this
   rule and rule 7.)
2. Change only the files the step names. Create or edit a file in `tests/` only when the step says so.
3. Do not read `core/metal_fx.metal`, `core/metal_fx.m`, `dotpipe/dotpipe.c` or `dotpipe/look_presets.c` whole. They are large.
   Search for the quoted text, then read around it.
4. Shader code lives in `core/*.metal` and is stored in the program at build time (`#embed`). `core/look_params.h` is put in
   front of `core/metal_fx.metal`, so its names work there. A function must be defined or declared above the line that uses it.
5. Do not change existing kernels, presets or golden hashes. New settings default to off, and off must give the same
   output, byte for byte.
6. Always build with `make -B`. Plain `make` can miss an edit.
7. Do not commit, push or switch branches. The user does that.
8. If a check still fails after two fixes, STOP and paste the output.

---

## 4. Current work

### Now: `PFX-glow-strings` (P1, P2)

The person in bright `PFX-dots-small` dots with a halo; the scene behind them in dim `PFX-strings`. No existing look changes.

**How it works.** A new last stage, `behind`, lays the finished person picture over a finished background picture. `dotpipe.c`
renders the background preset first, on a copy of the same frame, then the person's stack with `behind` at the end.

| Setting of `behind` | Default | Range | Meaning |
|---|---|---|---|
| `gain` | 1.1 | 0..4 | brightness of the person |
| `level` | 0.6 | 0..2 | brightness of the background |
| `halo` | 1.1 | 0..4 | strength of the glow around the person |
| `halo_r` | 28 | 0..200 | its radius, px at 720 wide |
| `inside` | 0.7 | 0..1 | how much of the glow also lies on the person |
| `mask_lo`, `mask_hi` | 0.5, 0.85 | 0..1, lo < hi | cutout: below lo is background, above hi is person |

**The sum**, per pixel, colours 0..255. `box(x, r)` is horizontal then vertical box blur of radius r, three times.

```
W  = width / 720
m  = box(clamp((mask - mask_lo) / (mask_hi - mask_lo), 0, 1), max(1, round(W)))
d  = min(person * gain, 255)
g  = min(box(d * m, round(halo_r * W)) * halo, 255) * mix(1, inside, m)
c  = mix(min(background * level, 255), d, m)
out = 255 - (255 - c) * (255 - g) / 255
```

- **P1:** the stage, the preset, a render script and `tests/look-13.sh`. **Check:** Claude recomputes the sum from the separate
  layers and compares; all 165 saved looks unchanged.
- **P2, after the user's yes:** two new lines in `tests/golden.sha256` and in the list in `tests/golden.sh`, a row in `README.md`.

### Done: code cleanup (C1 to C4, 2026-12-31)

- Shader code is in `core/*.metal`, stored in the program at build time. The `.m` files hold setup and dispatch.
- Stage numbers and setting numbers are in `core/look_params.h`, used by C and Metal. No bare numbers in shaders or comments.
- The looks are in `dotpipe/look_presets.c`. `dotpipe.c` went from 2,729 to 1,152 lines.
- All 165 golden looks are unchanged; settings, look and memory checks pass.
- Small leftover for the next step: in `AGENTS.md`, Layout, `look_presets.c` belongs on the `dotpipe/` line.

### Done: match the reference videos

Built, picked by the user on 2026-12-31, and locked in `tests/golden.sha256` (165 hashes in all). The old steps are in git
history before this version of the file.

| Preset | Dots or lines | Note |
|---|---|---|
| `PFX-dots-small` | 4 px apart | main dots look |
| `PFX-dots-medium` | 6 px | |
| `PFX-dots-large` | 8 px | |
| `PFX-lines-fine` | rows 3.6 px apart | equal with `PFX-matrix-x` |
| `PFX-strings-hot` | shimmer | main shimmer |
| `PFX-strings` | shimmer | plain green |

- Dots show the full scene and follow the head (`ccball.follow=1`).
- Flicker in both shimmer looks is `wiggle(10,0.07,131)`. **Do not raise the 0.07.** Fast, strong flashing can trigger
  seizures.
- Turned down by the user, so do not build on them: finer face dots (`ccball.detail`), depth from the body
  (`ccball.body`), drifting particles (`--swarm`).

### Done: settings and slot names (T1 to T5, 2026-12-31)

- `core/look_params.h` is the only list of slot numbers. C and Metal both read it.
- `--look-set` and `--look-anim` use one table in `dotpipe/dotpipe.c`. A name that does not belong to its stage is refused by
  name. Eight settings that wrote to the wrong slot, or were refused, now work.
- `tests/look-params.sh` checks all 94 setting names against their slots, and that each one changes the picture.
- No bare slot numbers are left in `dotpipe.c` or `core/metal_fx.m`. **A new setting needs:** a constant in the header, a row
  in the table, a line in that test.
- All 165 golden looks are unchanged. The step instructions are in git history.
- `PFX-transition` stays as it is, without the zoom blur (user, 2026-12-31).

---

### Done: S1 to S4 (2026-12-31)

- **S1:** one render script per new look, `run-scripts-dotpipe/model-*.sh`. Shimmer looks have no `matte` stage, and
  `looks/render.sh` knows that.
- **S2:** `model-dots-2x.sh` and `model-lines-2x.sh`, 1440 px wide, picked by the user. `looks/render.sh` has `-w` (width) and
  `-s` (extra settings).
- **S3:** `tools/flowtest` measures movement. Vision's optical flow **revision 1** is right (5.00, 3.00 for a 5, 3 shift) at
  about 14 ms per frame; **revision 2 reads about a third of the true movement, do not use it.** On `model.mp4` the
  difference between frames falls from 5.7 to 1.4. Vision needs IOSurface buffers for this.
- **S4:** the dots follow the face nearest to the last one, not the largest. Test in `tests/look-10.sh`.

---

## 5. Later plans

Not for Glimmer yet. Claude moves the next one into section 4 with exact steps and checks.

### Next looks

| Look | State |
|---|---|
| Readable face | mostly done: dark areas are lifted and the glow is softer in the dots looks |
| Sharper fine detail | done: the double-size looks |
| Dots that stick to the person | dropped: the user saw the trial clip and prefers today's neat rows |
| Depth from the body, edges that drift apart | dropped: the user turned down both trials |

### Still open

- **Dogs and cars:** a dog works: `--subject any` cut it out cleanly in the nine frames checked. A car is untried; the user adds
  `inputvideos/car.mp4` first, 3 to 10 seconds.
- **Bright videos:** leave as they are. The user prefers today's strong glow to a darker setting (`exposure=-0.5`, `gamma=1.0`),
  which "just looks like a dot filter rather than an overall cyberpunk effect" (2026-12-31). Do not trade glow for clarity.
- **Two people swapping places:** fine. Both stay cut out, and the grid repeats every 4 px, so a change of face cannot show as a
  big jump.
- **Still camera:** with `ccball.follow=1` the dots on the wall shift about 1.3 px per frame; with `follow=0` they stay still.
  The user could not see a difference, so nothing changes (2026-12-31).
- **Dots looks and macOS updates:** they use Apple's face finder, so an update may shift them and break their hashes. Check by
  eye before changing a hash.
- **Steadier face finding:** `core/matte.m` gives Vision buffers without IOSurface. In a trial, the same face wobbled a little
  less with it. It would shift the approved dots looks slightly, so only with new hashes and the user's eyes.

### Options, not planned

Only if the user asks for them later.

- **Flashes on the beat (later, user 2026-12-31):** pulse with the music instead of at a fixed rate, with a limit on how fast and hard it flashes.

---

## 6. Reference

Metal only: every effect runs as a Metal kernel, on Apple silicon (arm64), macOS 14 or later. `RETROFX_BACKEND` unset or
`metal` works; `cpu` and `dual` exit with "CPU backend removed".

### Approved looks (all on `model.mp4` unless noted)

Scripts are in `run-scripts-dotpipe/` and take `[-i input] [-o output]`.

| Look | Recipe | Stage-1 lift | Script |
|---|---|---|---|
| dot.portal T (approved 09-27) | `--dotportal 18 70 5 100 100 800 100 360 360 100` | `eq=gamma=2.0` | `model-gamma-dotportal-metal.sh` |
| dot.portal T, inverted first (not yet eyeball-approved) | same | `eq=gamma=2.0,negate` | `model-gamma-dotportal-invert-metal.sh` |
| dot.spacengrave (approved 09-23) | `--spacengrave 5 85 80 68 200 78 360 100 5` | `eq=gamma=1.5` | `model-gamma-spacengrave-metal.sh` |
| spacengrave, inverted first ("amazing", approved 09-27) | same | `eq=gamma=1.5,negate` | `model-gamma-spacengrave-invert-metal.sh` |
| spacengrave + vapor comet, half speed (approved 09-27) | + `--vapor 2 95 60 90` | `eq=gamma=1.5` | `model-gamma-spacengrave-vapor-metal.sh` |
| spacengrave contour + density (Step 5 pick) | `--spacengrave 5 55 80 68 200 78 360 100 5 0 80 40` | `eq=gamma=1.5` | `model-gamma-spacengrave-contour-metal.sh` |
| dot.portal long dash (Step 6 pick) | `--dotportal 18 70 5 100 100 800 100 360 360 100 1 500` | `eq=gamma=2.0` | `model-gamma-dotportal-dash-metal.sh` |
| dot.portal stipple (Step 8b) | `--dotportal 18 70 5 100 100 800 100 360 360 100 0 0 1` | `eq=gamma=2.0` | `model-gamma-dotportal-stipple-metal.sh` |
| dot.portal depth layers (Step 9) | `--dotportal 18 70 5 100 100 800 100 360 360 100 0 0 0 50 8` | `eq=gamma=2.0` | `model-gamma-dotportal-depth-metal.sh` |
| swarm (Step 10) | `--swarm 12 40 30 25 1` | `eq=gamma=1.5` | `model-gamma-swarm-metal.sh` |
| vintage stack (10-effect chain) | - | - | `model-vintage-metal.sh` |

### Knobs that matter

- **dot.portal** (15 values: size fill gate halftone relief level glow color color2 crisp shape aspect layout depth
  split): `fill` brightness lever; `level` caps ~200; white (360) = max luminance; `gate` ≤ 5-8 on model.mp4 (30 =
  black); `relief`+`crisp` bend dots. Shape 0 round / 1 dash / 2 ring / 3 cross; `aspect` 100-500 (0 = 300); layout 0
  grid / 1 stipple; depth 0-100.
- **dot.spacengrave** (12 values): Step 5 pick `fill 55`, `texture 0`, `contour 80`, `density 40`; `texture` no-op at
  `fill 85`.
- **--vapor** (last; `slow decay faint streak [dir]`): trail only where ink advanced horizontally. Approved `2 95 60 90`
  on spacengrave; portal+vapor rejected.
- **--swarm** (`pitch life drift birth shape [cap]`): particles born on subject; `pitch < 4` rejected; `SWARM_DEBUG=1`
  per frame.

### Tuning loop

1. 4-second probe with `tools/probe4s.sh`, one letter per variant. It encodes yuv444p, because 4:2:0 mangles thin dots.
2. The user watches the clips and names the winner.
3. Lock the winner into the run script, verify full length (frame count = source × slow), prune losing samples on
   request.

### Pitfalls

- "Metal unavailable/failed" means the effect did not run: a failure, not a fallback. `ffmpeg` and `ffprobe` live in
  `/opt/homebrew/bin`.
- Use `-fps_mode passthrough` or `vfr`, not `-vsync`.
- Changing an effect's math: edit the Metal kernel, reverify with `tools/verify.sh`, keep "dial 0 = byte-identical", then
  `tests/golden.sh` and `tests/parity.sh <effect>` against `../dotfx-cpu-ref` (never edit that folder).
- `--vapor` is parsed in `dotpipe/dotpipe.c`, with kernels in `core/fx_stream.m`; RGB24 stride is `w*3`.
