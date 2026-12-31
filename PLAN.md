# dot.fx plan

The one file to follow. Glimmer writes all the code. Claude plans, runs Glimmer one step at a time, reviews and commits (how:
`WORKFLOW.md` in the navigator repo, `ai-setup/delegate`). The user picks looks and pushes.

**Now:** steps S1 to S4 (user said go, 2026-12-31). Steps T1 to T5 (settings and slot names) are done.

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
| S1 | makes one render script per new look, renders all six in full | watch the six clips; commit |
| S2 | adds the two double-size looks the user picked | watch `model-dots-2x` and `model-lines-2x` |
| S3 | writes a small tool that measures movement | paste the numbers to Claude; commit |
| S4 | keeps the dots on the same person when there are several | check for `UNCHANGED`; commit, ask Claude to review |

S1 to S4 don't depend on each other.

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

These replace every "STOP", "pause", "wait" and "do not commit" rule in `AGENTS.md`, this file and `plan/`, for this run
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
3. Do not read `core/metal_fx.m` or `dotpipe/dotpipe.c` whole. They are about 300 KB together. Search for the quoted
   text, then read around it.
4. Shader code in `core/metal_fx.m` lives inside C strings. Every shader line starts with `"` and ends with `\n"`. A
   function must be defined or declared above the line that uses it.
5. Do not change existing kernels, presets or golden hashes. New settings default to off, and off must give the same
   output, byte for byte.
6. Always build with `make -B`. Plain `make` can miss an edit.
7. Do not commit, push or switch branches. The user does that.
8. If a check still fails after two fixes, STOP and paste the output.

---

## 4. Current work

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

## Now: S1 to S4

### Step S1: one render script per look

**Problem.** `looks/render.sh` always passes `--look-set matte.level=0`. The two shimmer looks have no `matte` stage, so
`dotpipe` stops with `--look-set: no such stage`. The README's example command fails for them in the same way.

**`looks/render.sh`:** for a preset whose name starts with `PFX-strings`, do not pass `--look-set matte.level=0`. For every
other preset the command stays exactly as it is. Update the comment at the top.

**`run-scripts-dotpipe/`:** six new files, each a copy of `model-dots.sh` with the name, comment, preset and output changed:

| File | Preset | Output |
|---|---|---|
| `model-dots-small.sh` | `PFX-dots-small` | `outputvideos/model-dots-small.mp4` |
| `model-dots-medium.sh` | `PFX-dots-medium` | `outputvideos/model-dots-medium.mp4` |
| `model-dots-large.sh` | `PFX-dots-large` | `outputvideos/model-dots-large.mp4` |
| `model-lines-fine.sh` | `PFX-lines-fine` | `outputvideos/model-lines-fine.mp4` |
| `model-strings-hot.sh` | `PFX-strings-hot` | `outputvideos/model-strings-hot.mp4` |
| `model-strings.sh` | `PFX-strings` | `outputvideos/model-strings.mp4` |

**`README.md`:** below the example command, add one line: for the shimmer looks, leave out `--look-set matte.level=0`.
Commit `README.md` with this step.

**Check:**

```sh
for n in dots-small dots-medium dots-large lines-fine strings-hot strings dots; do
  sh run-scripts-dotpipe/model-$n.sh || echo "FAILED $n"
  ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 outputvideos/model-$n.mp4
done
```

Expect `wrote ...` and `274` seven times, and no `FAILED`. `dots` is the old look, to show it still renders. STOP.

### Step S2: double-size versions

**Picked by the user, 2026-12-31**, from zoomed side-by-sides: the double-size finer dots and the double-size fine lines.
They stay at double size, 1440 px wide.

| New script | Preset | Extra settings | Output |
|---|---|---|---|
| `model-dots-2x.sh` | `PFX-dots-small` | `ccball.pitch_px=6 ccball.relief_r=10 ccball.relief_amp=300` | `outputvideos/model-dots-2x.mp4` |
| `model-lines-2x.sh` | `PFX-lines-fine` | `ccball.pitch_px=3.6 ccball.relief_r=10 ccball.relief_amp=300` | `outputvideos/model-lines-2x.mp4` |

**`looks/render.sh`:** two new options, `-w` and `-s`. Without them it behaves exactly as today.
- `-w 1440`: resize the input to this width first, with ffmpeg's `scale=1440:-2:flags=lanczos`, before `dotpipe`. The output
  has that size. Must be a whole even number from 16 to 8192, otherwise stop with a message. The height comes from ffmpeg's
  own rule, so it must match what ffmpeg makes: input height x 1440 / input width, rounded to the nearest even number.
- `-s "a.b=1 c.d=2"`: extra `--look-set` settings, after `matte.level=0`.

**The two scripts** are like `model-dots-small.sh`, passing `-w 1440` and `-s "..."` before `"$@"`. The settings are in px, so
they only look right at 1440 wide; that is why the width is fixed. Say so in the comment.

**`README.md`:** two lines about the double-size scripts, below the shimmer line.

**Check:** both scripts print `wrote ...`, `ffprobe` says `1440,2560` and 274 frames, and `model-dots-small.sh` still renders
the same frames as before (compare with `ffmpeg -f framemd5`). STOP.

### Step S3: measure movement

**Why.** Today the whole dot grid moves with the head, so arms slide past their dots and the background slides too. The next
big step is dots that move with each part of the picture. That needs the movement of every area between frames. This step
only measures whether Apple's motion finder is good and fast enough. It changes no look.

New file `tools/flowtest.m`, and a line for it in `tools/TOOLS.md`. Objective-C, Vision and CoreVideo only, no ARC, same
compiler flags as `dotpipe`. Do not touch `core/`, `dotpipe/` or the `Makefile`. Ignore the binary `tools/flowtest` in
`.gitignore`.

Usage: `flowtest <width> <height>`, raw RGB24 frames on stdin, results on stdout. Exit non-zero with a message on bad
arguments, a partial frame, fewer than two frames, or a Vision error.

For every pair of neighbouring frames A and B:
1. Run `VNGenerateOpticalFlowRequest`, accuracy `VNGenerateOpticalFlowRequestComputationAccuracyMedium`, output format
   `kCVPixelFormatType_TwoComponent32Float`. Time the call only.
2. The result is a movement (x, y) in px for each pixel. Its direction and sign are easy to get wrong, so settle them with
   the self-test below, not by guessing. In this tool, "movement" means: what is at (x, y) in A is at (x + dx, y + dy) in B,
   y down.
3. `still`: mean absolute brightness difference between A and B, 0 to 255.
4. `moved`: the same after shifting B back by the movement: compare A at (x, y) with B at (x + dx, y + dy), bilinear, leaving
   out pixels that land outside the picture.
5. Print one line: `f=N ms=T still=S moved=M dx=X dy=Y`, where X and Y are the median movement.

At the end print one line with the median and slowest `ms`, and the median `still` and `moved`.

**Self-test:** `flowtest --selftest` makes its own 720x1280 picture of smooth random blobs, and a second one shifted 5 px
right and 3 px down. PASS when the median movement is within 0.5 px of (5, 3) and `moved` is under half of `still`.
Print `PASS: selftest` or `FAIL: selftest` with the numbers, and exit 0 or 1.

**Check:**

```sh
cc -std=c99 -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=14.0 -o tools/flowtest tools/flowtest.m -lm -framework Foundation -framework Vision -framework CoreVideo
tools/flowtest --selftest
ffmpeg -nostdin -v error -t 4 -i inputvideos/model.mp4 -f rawvideo -pix_fmt rgb24 - | tools/flowtest 720 1280 | tail -4
```

Expect no warnings, `PASS: selftest`, then the numbers. STOP. Claude reads them. Good signs: `moved` well under `still`, and
under about 30 ms per frame.

### Step S4: keep following the same person

**Problem.** `matte_face` in `core/matte.m` always takes the largest face. With two people the choice can swap from one frame
to the next, and the whole dot grid jumps.

**The test first.** Add to `tests/look-10.sh`:
- Take the 1.5 s frame of `model.mp4`. Build two streams of 11 frames, 1440x1280. The left half is always that frame. The
  right half is the same frame scaled around its centre, cropped or padded with black to 720x1280.
- Stream A: the right half is 95% in every frame. Stream B: it grows from 95% to 105%, 1% per frame.
- Run both with `--look-stack ccball`, `pitch_px=16 size_min=15 size_max=95 shading=0 displace=0 follow=1`.
- In the last frame, the first 600 pixel columns of A and B must be identical.

It must FAIL before the change. If it passes, Vision did not see both faces: STOP and report it.

**`core/matte.m`:** remember the centre and height of the last chosen face. `matte_begin_frame(0)` forgets it.
- Nothing remembered: take the largest face, as today.
- Otherwise take the face whose centre is nearest the remembered one, if it is within 1.5 remembered face heights. If none
  is that near, take the largest.
- No face in this frame: keep what is remembered.

With one person in the picture nothing may change.

**Check:**

```sh
make -B && for t in 10 09 07; do bash tests/look-$t.sh | grep -v '^PASS'; done
bash tests/golden.sh | sort > outputvideos/night/golden-after.txt
diff outputvideos/night/golden-before.txt outputvideos/night/golden-after.txt && echo UNCHANGED
```

Expect no `FAIL` (one `SKIP` about `dog.mp4` is fine), then `UNCHANGED`. STOP. Claude reviews.

---

## 5. Later plans

Not for Glimmer yet. Claude moves the next one into section 4 with exact steps and checks.

### Next looks

| Look | State |
|---|---|
| Readable face | mostly done: dark areas are lifted and the glow is softer in the dots looks |
| Sharper fine detail | step S2, the double-size looks |
| **Dots that stick to the person** | the next big one; waits for the numbers from step S3 |
| Depth from the body, edges that drift apart | dropped: the user turned down both trials |

**Dots that stick to the person.** Each area's dots follow that area's movement, so arms and hair carry their own dots and
the background stays still.
- Good when: dots stay on a raised arm as it moves, and the wall behind does not slide.
- Watch for: dots bunching up or leaving gaps, and wobble when the person stands still.

### Still open

- **Dogs and cars:** `--subject any` works on `model.mp4` but was never tried on an animal or a car. The user adds
  `inputvideos/dog.mp4` and `inputvideos/car.mp4` first, 3 to 10 seconds each.
- **Dots looks and macOS updates:** they use Apple's face finder, so an update may shift them and break their hashes. Check by
  eye before changing a hash.
- **Code cleanup:** [`plan/metal-files.md`](plan/metal-files.md), effects in `.metal` files. No look changes. Claude updates it
  to today's code first.

### Options, not planned

Only if the user asks for them later.

- **Different looks for person and background:** for example crisp dots on the person, with dim lines or shimmer behind.
  The person cutout already exists.
- **Flashes on the beat:** pulse with the music instead of at a fixed rate, with a limit on how fast and hard it flashes.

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
