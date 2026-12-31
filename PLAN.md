# dot.fx plan

The one file to follow. Claude plans and reviews. Glimmer writes all the code. The user runs each step by hand and
commits.

**Now:** match the reference videos. Nothing has been run yet. **Do the setup, then either go step by step from A1 or use the**
**[overnight run](#overnight-run).**

1. [Setup](#1-setup-user-once)
2. [Steps](#2-steps)
3. [Rules for Glimmer](#3-rules-for-glimmer)
4. [Current work](#4-current-work-match-the-reference-videos)
5. [Later plans](#5-later-plans)
6. [Reference](#6-reference)

---

## 1. Setup (user, once)

You need an Apple silicon Mac to build and test. Glimmer itself can run on another machine.

```sh
xcode-select --install          # skip if already installed
brew install ffmpeg-full && brew link --overwrite --force ffmpeg-full
git clone https://github.com/stevelerner/dot.fx && cd dot.fx    # or go to your copy and run: git pull
git switch -c reference-looks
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

`golden: 153 of 153 match` is ideal. Fewer means this Mac gives slightly different bytes, which is fine: later checks
compare against this file. Never run `golden.sh --update`.

---

## 2. Steps

One new Glimmer session per step. Paste this from the repo folder, changing only the step:

> Read AGENTS.md and PLAN.md. Do step A1 only. Follow the plan exactly. Run the step's check, paste its raw output,
> then stop.

| Step | Glimmer does | Then you |
|---|---|---|
| A1 | renders 8 trial clips, no coding | watch `outputvideos/probe-ref1.mp4` to `probe-ref8.mp4`; tell Claude the best of 1 to 5, and 6 or 7. `ref5` flashes |
| B1 | writes the shimmer test | check that it FAILS, as expected; commit |
| B2 | adds the `dashes` effect | check that only test 9 fails; commit |
| B3 | adds the `PFX-strings` look | check for `UNCHANGED`; commit, push, ask Claude to review |
| B4 | renders 4 shimmer clips, after the review | watch `outputvideos/probe-str1.mp4` to `probe-str4.mp4`; tell Claude your pick |

You can start B before picking from A1.

- **Commit** after each good coding step: `git add core dotpipe tests && git commit -m "shimmer B1"`. Don't use
  `git commit -am`: it leaves out new files, such as the new test.
- **Push for review:** `git push -u origin reference-looks`. Claude reviews
  `git diff main...reference-looks -- core dotpipe tests`.
- **Stuck** after two fixes: stop, and bring Claude the output and `git diff`.

### Overnight run

Glimmer works through the queue below without waiting for you. It commits to the branch, never pushes, and leaves a log
and clips for the morning. Nothing in the queue needs your picks. This has not been tried yet, so do the rehearsal.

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
   Watch it finish N1 and start N2 with no permission question. If it asks for something, fix that setting first.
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
4. **Commit** after each coding item that passes: `git add core dotpipe tests tools Makefile .gitignore`, then
   `git commit -m "night N4: dashes stage"`. Work only on `reference-looks`. Never push, switch branch or rewrite history.
5. **If a check still fails after two fixes,** give up on that item:
   - save the work: `git diff > outputvideos/night/N4-failed.patch`, and move any new files you made into
     `outputvideos/night/`;
   - put the code back: `git restore core dotpipe tests tools Makefile .gitignore`;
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
| N1 | Check the setup: branch is `reference-looks`, `git status` clean, the `ls` line in section 1 lists all three, numpy works. If the baseline file is missing, record it as in section 1 | - |
| N2 | Step A1, trial clips | N1 |
| N3 | Step B1, the test. It FAILING because `dashes` does not exist is the expected result | N1 |
| N4 | Step B2, the stage. Only test 9 may fail | N3 |
| N5 | Step B3, the preset. Must print `UNCHANGED` | N4 |
| N6 | Step B4, shimmer clips | N5 |
| N7 | Look trials, below | N1 |
| N8 | `plan/foundations.md`, step A1 only | N1 |
| N9 | `plan/foundations.md`, step A2 only. Log every finding, fix none. The item is `done` if the test runs and catches its own planted mistake | N8 |
| N10 | `plan/halftone.md`, step 1 | N1 |
| N11 | `plan/halftone.md`, step 2 | N10 |
| N12 | `plan/halftone.md`, step 3. Compare golden as in step B3 | N11 |
| N13 | `plan/halftone.md`, step 4, clips | N12 |
| N14 | `plan/halftone-speed.md`, step 1 | N12 |
| N15 | `plan/halftone-speed.md`, step 2 | N14 |
| N16 | Tuning clips, below | N5 or N12 |
| N17 | `plan/subject.md`, step 1 | N12 |
| N18 | `plan/subject.md`, step 2. Use `model.mp4`, plus `dog.mp4` and `car.mp4` only if they exist. Log the numbers and carry on | N17 |
| N19 | `plan/detail.md`, step 1 | N17 |
| N20 | `plan/detail.md`, step 2 | N15, N19 |
| N21 | `plan/detail.md`, step 3 | N20 |
| N22 | `plan/follow.md`, step 1 | N21 |
| N23 | `plan/follow.md`, step 2 | N22 |
| N24 | `plan/body-shape.md`, step 1 | N17 |
| N25 | `plan/body-shape.md`, step 2 | N15, N24 |
| N26 | Combination clips, below | N12 |
| N27 | `plan/preview.md`, step 1. Run only its test; open no window | N1 |
| N28 | Save one still per clip, below. Then finish the log | - |

- "Needs" lists items that must be `done`. With "or", one is enough.
- This queue overrides "not for Glimmer yet", "don't start" and "Claude reviews" notes in section 5 and `plan/`.
- **Do not do `plan/foundations.md` Parts B to D.** They move the code that N14 to N25 quote.
- Line numbers in `plan/` have shifted. Find code by the quoted text.
- Wherever a plan says golden, run it as in step B3 and expect `UNCHANGED` against `golden-before.txt`.
- Do not start anything else after N28.

**N7: look trials.** First looks at L1, L2 and L5 in section 5, with no code changes. Run it all in one shell. If one clip
fails, log it and go on to the next.

```sh
D="--look PFX-matrix-dots --look-set matte.level=0 pulse.depth=0"
FINE="ccball.pitch_px=4 ccball.size=50"
SOFT="glow#2.intensity=0.5 glow#3.intensity=0.6"

tools/probe4s.sh face1 - $D $FINE exposure.gamma=1.5
tools/probe4s.sh face2 - $D $FINE exposure.gamma=1.5 $SOFT
tools/probe4s.sh face3 - $D $FINE exposure.gamma=2.0 $SOFT
tools/probe4s.sh face4 - --look PFX-matrix-x --look-set matte.level=0 ccball.pitch_px=1.8 exposure.gamma=1.5 $SOFT

ffmpeg -nostdin -y -v error -t 4 -i inputvideos/model.mp4 -vf scale=1440:-2:flags=lanczos -crf 12 outputvideos/night/model-2x.mp4
IN=outputvideos/night/model-2x.mp4 tools/probe4s.sh clean2x - $D ccball.pitch_px=8 ccball.size=50 ccball.relief_r=10 ccball.relief_amp=300
ffmpeg -nostdin -y -v error -i outputvideos/probe-clean2x.mp4 -vf scale=720:-2:flags=lanczos -crf 20 -pix_fmt yuv444p outputvideos/probe-clean1.mp4

tools/probe4s.sh drift1 eq=gamma=1.5 --swarm 12 40 30 25 1
tools/probe4s.sh drift2 eq=gamma=1.5 --swarm 8 60 60 25 0
```

| Clip | Shows | Compare with |
|---|---|---|
| `face1` | dark areas lifted before the dots | `ref2` |
| `face2` | plus a weaker wide glow | `face1` |
| `face3` | dark areas lifted more | `face2` |
| `face4` | the same idea on fine Lines | `ref7` |
| `clean1` | drawn at double size, then shrunk | `ref2` |
| `drift1` | today's drifting particles | - |
| `drift2` | smaller, rounder, longer-lived, more drift | `drift1` |

**N16: tuning clips.** No code changes. Skip the `str` lines if N5 failed, and the rest if N12 failed. If one clip fails,
log it and go on to the next.

```sh
P="--look PFX-strings --look-set"
tools/probe4s.sh str5 - $P dashes.cell_w=3 dashes.cell_h=3
tools/probe4s.sh str6 - $P dashes.wave_amp=12
tools/probe4s.sh str7 - $P dashes.wave_period=80

H="--look PFX-halftone --look-set matte.level=0 pulse.depth=0"
SOFT="glow#2.intensity=0.5 glow#3.intensity=0.6"
tools/probe4s.sh half1 - $H
tools/probe4s.sh half2 - $H ccball.size_gamma=0.75
tools/probe4s.sh half3 - $H ccball.size_gamma=1.0
tools/probe4s.sh half4 - $H $SOFT
tools/probe4s.sh half5 - $H $SOFT exposure.gamma=1.5
tools/probe4s.sh half6 - $H $SOFT exposure.gamma=1.5 ccball.pitch_px=6
tools/probe4s.sh half7 - $H $SOFT exposure.gamma=1.5 ccball.pitch_px=4
```

**N26: combination clips.** No code changes. Skip a clip if it uses a setting whose item failed: `detail` N21, `follow`
N22, `body` N25. `all2` also needs N23.

```sh
H="--look PFX-halftone --look-set pulse.depth=0 glow#2.intensity=0.5 glow#3.intensity=0.6 exposure.gamma=1.5"
tools/probe4s.sh all0 - $H
tools/probe4s.sh detail1 - $H ccball.detail=1
tools/probe4s.sh follow1 - $H ccball.follow=1
tools/probe4s.sh body1 - $H ccball.body=0.5
tools/probe4s.sh body2 - $H ccball.body=1
tools/probe4s.sh all1 - $H ccball.detail=1 ccball.follow=1 ccball.body=0.5
tools/probe4s.sh all2 - --subject any $H ccball.detail=1 ccball.follow=1 ccball.body=0.5
```

Compare each with `all0`, which has none of the new settings.

**Checking clips (N2, N6, N7, N13, N16, N26).** `tools/probe4s.sh` can hide an error, so check every new clip: it exists and lasts
about 4 seconds.

```sh
for f in outputvideos/probe-*.mp4; do echo "$f $(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f")"; done
```

**N28: stills.**

```sh
mkdir -p outputvideos/night/stills
for f in outputvideos/probe-*.mp4; do ffmpeg -nostdin -y -v error -ss 2 -i "$f" -frames:v 1 "outputvideos/night/stills/$(basename "$f" .mp4).png"; done
```

#### In the morning (user)

1. Read the top of `outputvideos/night/log.md`, then watch the clips. `ref5` flashes.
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

## 4. Current work: match the reference videos

**Goal.** Finer dots, finer lines, and the vertical shimmer we don't have yet. Part A tries existing settings. Part B
adds the shimmer. Part C, planned after your picks, turns the winners into looks.

### What the videos show

Measured on compressed 720 px wide clips, so sizes are approximate.

| | Videos | Ours today |
|---|---|---|
| dots | about 3.6 px apart | 8 px apart |
| lines | rows about 3.6 px apart | 7.2 px apart |
| shimmer | dashes 4-5 px wide, 1 px tall, in wavy vertical strings about 23 px apart; new pattern every frame | none |
| pulse | 3 per second, strong, before the glow | one per 2 s, 20%, after the glow |
| depth | sharp; edges burst into loose dots | blurred (`relief`), so edges stay smooth |

In `PFX-matrix-dots` and `PFX-matrix-x` the `displace` wiggle does nothing: relief is on, and the shader then ignores
`displace`. Trials 3 to 5 turn relief off.

Where to look in the videos:

| Video | Lines | Dots | Shimmer |
|---|---|---|---|
| `lines` | all | - | - |
| `lines and vertical waves` | 1.5-6.4 s, 8.3-9.9 s | - | 0-1.5 s, 6.4-8.3 s, 9.9 s-end |
| `lines and dots` | 1.2-4.9 s, 7.8 s-end | 0-1.2 s, 4.9-7.8 s | - |
| `lines and dots2` | 0-2.5 s, 6.0 s-end | 2.5-6.0 s | - |
| `lines and dots3` | 2.8-6.1 s, 9.7 s-end | 0-2.8 s, 6.1-9.7 s | - |

Method sources, all under `https://editingvisuals.com/blogs/tutorials/`: `matrix-modulation-effect-after-effects`
(shimmer), `matrix-particle-effect-after-effects`, `particle-glitch-effect-after-effects`,
`particle-modulation-effect-after-effects`.

### Step A1: render the trial clips

No code changes. Each command writes a 4-second clip to `outputvideos/probe-<name>.mp4`. Run it all in one shell.

```sh
make -B
D="--look PFX-matrix-dots --look-set matte.level=0 pulse.depth=0"
FINE="ccball.pitch_px=4 ccball.size=50"
SHARP="ccball.relief_r=0 ccball.relief_amp=0 ccball.displace=100"
JUMP="ccball.displace=posterize(8,wiggle(8,50,7))"
FLICK="exposure.exposure=$(awk 'BEGIN{for(f=0;f<=120;f+=5)printf "%s%d:%g",(f?",":""),f,(f%10?1.3:-0.3)}')"

tools/probe4s.sh ref1 - $D
tools/probe4s.sh ref2 - $D $FINE
tools/probe4s.sh ref3 - $D $FINE $SHARP
tools/probe4s.sh ref4 - $D $FINE $SHARP --look-anim "$JUMP"
tools/probe4s.sh ref5 - $D $FINE $SHARP --look-anim "$JUMP" "$FLICK"
tools/probe4s.sh ref6 - --look PFX-matrix-x --look-set matte.level=0
tools/probe4s.sh ref7 - --look PFX-matrix-x --look-set matte.level=0 ccball.pitch_px=1.8
tools/probe4s.sh ref8 - --look-stack exposure,diffuse,glow --look-set exposure.exposure=0.5 diffuse.error_across=0.9
```

| Clip | Shows |
|---|---|
| `ref1` | today's Dots, pulse off |
| `ref2` | finer, smaller dots |
| `ref3` | plus sharp depth: do edges burst into dots? |
| `ref4` | plus depth that jumps about 8 times a second |
| `ref5` | plus a 3-per-second flicker before the dots |
| `ref6` | today's Lines |
| `ref7` | Lines with rows 3.6 px apart |
| `ref8` | the diffusion we already have, to compare with Part B |

**Check:** all eight files exist, and `ffprobe` shows about 4 seconds for each. If a command fails, paste its error and
STOP. Do not change the numbers.

**STOP. The user watches.** `ref5` flashes: skip it if flashing light is a problem for you. At 720 px wide these dots
are only about 2 px across, so they may look rough. If so, the next trial is a larger input.

### Part B: how the shimmer works

Walk along each row of small cells and add up brightness. When the total reaches one half, draw a dash and subtract one.
Bright areas get dashes close together, dark areas far apart. Every row starts the same way, so on smooth areas the
dashes line up into vertical strings. A small change in exposure moves every string, which gives the shimmer.

This is our own version. It should give strings like the videos, but that is a prediction, not a result.

New stage `dashes`, number 21. Sizes are px at 720 wide and scale with the width.

| Slot | Name | Default | Allowed | Meaning |
|---|---|---|---|---|
| `p[0]` | `carry` | 0.9 | 0 to 1 | how much leftover brightness moves to the next cell; lower drops dark areas |
| `p[1]` | `cell_w` | 4 | 1 to 100 | dash width |
| `p[2]` | `cell_h` | 4 | 1 to 100 | distance between rows |
| `p[3]` | `dash_h` | 1 | 1 to `cell_h` | dash height |
| `p[4]` | `wave_amp` | 0 | 0 to 100 | how far the strings bend sideways |
| `p[5]` | `wave_period` | 40 | 1 to 2000 | height of one bend |
| `p[6]` | `wave_speed` | 0 | -20 to 20 | bends per second |

### Step B1: the test

New file `tests/look-12.sh`, in the style of `look-08.sh` (numbers 09 to 11 belong to later plans). Use
`--look-stack dashes`. Unless stated, frames are 720x64, `cell_w=4 cell_h=4 dash_h=1 wave_amp=0`.
"Lit" means a pixel above 127.

1. Flat grey 64, `carry=1`: the share of lit pixels is 0.0627, within 10%.
2. Same input: every group of 4 pixel rows is identical to the first group, and only its first row has lit pixels.
3. Same input at grey 128: about twice as many lit pixels as at 64, within 10%.
4. Flat grey 8, `carry=0.9`: no lit pixels.
5. Grey 64, `carry=1 wave_amp=8`: the groups are no longer all identical, and the lit share is still within 10% of 0.0627.
6. Two equal frames with `wave_amp=8 wave_speed=0`: equal outputs. With `wave_speed=1`: different outputs.
7. Size 721x65 with `wave_amp=8`: exit 0 and the right number of bytes.
8. Refused, with a message starting `--look-set: dashes`: `carry` of -0.1, 1.1 and nan; `cell_w=0`; `cell_h=0`;
   `dash_h=5` with `cell_h=4`; `wave_amp=-1`; `wave_period=0`; `wave_speed=nan`.
9. `--look PFX-strings` on 10 frames of `model.mp4`: exit 0, two runs identical, output not all black.

**Check:** `bash tests/look-12.sh` runs and FAILS, because the stage does not exist yet. Paste the output. STOP.

### Step B2: the stage and its settings

**`core/look.h`:** add `LOOK_STAGE_DASHES`, value 21, directly above `LOOK_STAGE_COUNT`.

**`dotpipe/dotpipe.c`:**
- `look_stage_id`: the name `dashes` gives the new stage.
- `look_set_stage`: set the seven defaults.
- `look_apply_sets` and `look_anim_key_pi`: add all seven names with the slots above, only when the stage is `dashes`.
  The stage name is `names[k]` in the first function and `stage` in the second.
- After the matte check at the end of `look_apply_sets`, check every `dashes` value: finite, and in the allowed range.
  Otherwise call `die()` with a message starting `--look-set: dashes <name>`.

**`core/metal_fx.m`:** new kernel `look_dashes`, directly below `look_diffuse`. Buffers: 0 `src` (float4), 1 `dst`
(float4), 2 `LookP`. One thread handles one whole row of cells.

- **Sizes.** Scale is width / 720. `cell_h` and `dash_h` become whole pixels: scale, round, at least 1, and `dash_h` at
  most `cell_h`. `cell_w` and `wave_amp` stay fractional after scaling; `cell_w` is at least 1.
- **Threads.** Thread number is the row number. The row count is height / `cell_h`, rounded up. Extra threads return at
  once. A thread writes only its own pixel rows and never past the bottom of the picture.
- **Start black.** Fill all pixel rows of this cell row with black, alpha 1.
- **Wave.** One sideways offset for the whole row: `wave_amp` × sin(2π × (row's top pixel / scaled `wave_period` +
  `wave_speed` × frame / 30)).
- **Cells.** Cell `i` starts at `i` × `cell_w` + offset. Begin and end a little outside the picture, far enough that the
  offset never leaves a gap at either edge. Every row begins at the same cell number, with nothing carried.
- **For each cell, left to right:**
  1. Read the source at the middle of the cell with `look_sample`. Take its brightness, 0 to 1, with the weights the
     other kernels use (0.299, 0.587, 0.114).
  2. Add what was carried from the previous cell.
  3. If the total is 0.5 or more, this cell gets a dash.
  4. Carry forward (total, minus 1 if there was a dash) × `carry`.
- **A dash** is pure white. It fills the top `dash_h` pixel rows of the cell row, from the cell's left edge to its right
  edge, both rounded to whole pixels and kept inside the picture.
- Nothing is carried between rows. That is what makes the strings line up.

**Connect it.** Search for `pipe_look_ccball_sway`. Add `pipe_look_dashes` beside its declaration, `GETPIPE` and release
lines. In the long `setComputePipelineState:` expression, add a first choice: a `dashes` stage uses `pipe_look_dashes`.
Nothing else in the dispatch changes. It starts one thread per pixel, which is more than enough.

**Check:** `make -B && bash tests/look-12.sh`. Only test 9, the preset, may FAIL. STOP.

### Step B3: the preset

File: `dotpipe/dotpipe.c` only. Add `PFX-strings` in `look_load_new_preset`, directly above `PFX-matrixscan`, in the same
style. Stages in this order; anything not listed keeps its default:

| Stage | Values |
|---|---|
| `exposure` | exposure 0.5 |
| `dashes` | `wave_amp` 6 |
| `tint` | black becomes (0, 10, 0), white becomes (0, 255, 0) |
| `glow` | threshold 10, radius 10, intensity 0.2 |
| `glow` | threshold 20, radius 250, intensity 0.6 |
| `glow` | threshold 30, radius 500, intensity 1.0 |
| `qca` | scale 100.3 |

In the animation table in `look_load_preset_anims`, animate its `exposure.exposure` with
`posterize(10,wiggle(10,0.2,131))`.

That moves the strings about 10 times a second while brightness changes by only about 15%. The videos flash hard at this
speed (about 9.6 times a second), which can trigger seizures. **Do not raise the 0.2.**

**Check** (golden takes about 3.5 minutes):

```sh
make -B && for t in 12 03 07; do bash tests/look-$t.sh | grep -v '^PASS'; done
bash tests/golden.sh | sort > outputvideos/night/golden-after.txt
diff outputvideos/night/golden-before.txt outputvideos/night/golden-after.txt && echo UNCHANGED
```

Expect no `FAIL`, then `UNCHANGED`. Any difference means an existing look moved: paste it.
**STOP. The user pushes the branch and Claude reviews.**

### Step B4: shimmer clips

No code changes.

```sh
P="--look PFX-strings"
tools/probe4s.sh str1 - $P --look-set dashes.wave_amp=0
tools/probe4s.sh str2 - $P
tools/probe4s.sh str3 - $P --look-set dashes.carry=0.97
tools/probe4s.sh str4 - $P --look-set exposure.exposure=-0.5
```

| Clip | Shows |
|---|---|
| `str1` | strings bent by the picture only |
| `str2` | plus the added wave: the preset |
| `str3` | more dashes in dark areas |
| `str4` | darker, so strings are further apart |

**Check:** all four files exist, about 4 seconds each.

**STOP. The user picks.** Compare with `lines and vertical waves.mp4` at 0-1.5 s. `str1` against `str2` matters most:
the Waves look deliberately has no added wave, so you may prefer that here too.

### Part C: after the picks (Claude plans this)

**Picks, 2026-12-31 (user).** Presets built from them, approved and golden-locked (165 hashes in all).

| Preset | From clip | Choice |
|---|---|---|
| `PFX-dots-small` | `half7` | main dots look, 4 px |
| `PFX-dots-medium` | `half6` | 6 px |
| `PFX-dots-large` | `half5` | 8 px |
| `PFX-lines-fine` | `ref7` | kept beside `PFX-matrix-x` |
| `PFX-strings` | `str11` | alternative shimmer; thicker, green; flicker cut from 0.2 to 0.07 |
| `PFX-strings-hot` | `str12` | main shimmer; brighter, more glow; same flicker cut |

- Dots show the full scene (`matte.level=0`) and follow the head (`ccball.follow=1`).
- Rejected: finer face dots (`detail`), depth from the body (`body`), drifting particles (`--swarm`, so L5 is dropped).

- New presets from the winners. Approved looks and their golden hashes stay as they are.
- If flicker wins: a `pulse` stage placed before the dots, which repeats forever. The flicker in `ref5` stops after 4 s.
  `pulse` counts 30 frames per second whatever `--fps` says, so 24 fps video would pulse 20% slow. Decide then whether to
  fix that.
- Faint colour drift on white dots, as in `lines and dots3.mp4` at 0-2.8 s.
- Separate dot width and height, only if `ref7` still looks wrong.
- Revisit `plan/detail.md`: with dots 4 px apart the face is about 22 dots across instead of 11, so splitting them may
  not be needed.
- Revisit `plan/halftone.md`: dots in the videos stay about the same size and change brightness. Halftone is a different
  look.

---

## 5. Later plans

Not for Glimmer, except the items in the overnight queue. When the current work is done, Claude moves the next one into section 4 with exact
steps and checks.

### Next: look better than the plugin

In this order, after the shimmer and your A1 picks. None of it has been tried. Each starts with a small trial, and you
pick before anything is built on top. All of it is off by default, so approved looks don't change.

| No. | Look | Builds on |
|---|---|---|
| L1 | readable face, no blown-out highlights | nothing |
| L2 | clean, round, even dots | nothing |
| L3 | dots that stick to the person | plans 1, 2, 4, 5, 6 |
| L4 | real depth | plans 2, 4, 7 |
| L5 | edges that break apart and drift | swarm; better after L3 |

**L1. Readable face.** In the videos dark faces sink into black, and bright areas turn flat white.
- Before the dots: even out light and shadow, by area, mostly on the person. Dark skin and hair keep their shape.
- After the dots: limit the glow so single dots stay visible in highlights.
- First trial, existing settings only: lift dark tones with `exposure.gamma`, and lower the second and third glow.
- Good when: eyes, nose and mouth can be made out in both a dark and a bright shot, and no large area is flat white.
- Watch for: brightness pumping as the person moves, and noise in dark areas.

**L2. Clean fine detail.** Small dots are only about 2 px across, so they look rough and uneven.
- Draw at double size, then shrink to the final size.
- First trial, no code: feed a double-size input with doubled `ccball.pitch_px`, then shrink the result with ffmpeg.
- Good when: dots look round and even, with no moving stripes across flat areas.
- Watch for: speed. It is four times the pixels.

**L3. Dots that stick to the person.** The plugin's grid stays fixed to the screen, so the person slides behind it.
- `plan/follow.md` moves the whole grid with the head. This goes further: each area's dots follow that area's movement,
  so arms and hair carry their own dots.
- Do `plan/follow.md` first. It is simpler and may be good enough.
- First trial: Apple's motion measurement between frames on 4 seconds of `model.mp4`. Report its speed and how far dots
  drift from the picture. Whether it is fast and steady enough is not known.
- Good when: dots stay on a raised arm as it moves.
- Watch for: dots bunching up or leaving gaps, and wobble when the person stands still.

**L4. Real depth.** Depth from brightness makes a white shirt pop out and dark hair sink in.
- Start with `plan/body-shape.md`: high in the middle of the person, falling to zero at the outline.
- Then, only if that looks too smooth, try a depth estimate that knows the nose is in front of the ears. That may need a
  downloaded AI model, so ask the user first.
- Good when: the person looks solid whatever they are wearing.
- Watch for: depth flickering from frame to frame.

**L5. Edges that break apart and drift.** In the videos loose dots jump around from frame to frame.
- Dots leave the edges of hair, hands and sleeves, more where movement is fast. They drift, slow down, shrink and fade.
- `--swarm` already keeps particles alive across frames, so extend that idea and draw them over the dots.
- First trial, no code: a `--swarm` clip next to the winning dots clip, to judge the movement on its own.
- Good when: a hand swipe leaves a short trail that settles, and the face stays clean.
- Watch for: a cloud that hides the person. Keep the number of loose dots limited.

### Options, not planned

Only if the user asks for them later.

- **Different looks for person and background:** for example crisp dots on the person, with dim lines or shimmer behind.
  The person cutout already exists.
- **Flashes on the beat:** pulse with the music instead of at a fixed rate, with a limit on how fast and hard it flashes.

### Earlier plans

The numbers show which plan needs which.

| No. | Plan | Result | Needs |
|---|---|---|---|
| 0 | [`foundations.md`](plan/foundations.md), Part A | a test build that catches memory bugs | nothing |
| 1 | [`halftone.md`](plan/halftone.md) | dot size follows tone | nothing |
| 2 | [`halftone-speed.md`](plan/halftone-speed.md) | about 6x faster halftone | 1 |
| 2b | [`foundations.md`](plan/foundations.md), Parts B to D | effects in `.metal` files, named settings, wrong slots fixed | 2 |
| 3 | [`preview.md`](plan/preview.md) | looping preview window, settings in a text file | nothing; smooth playback needs 2 |
| 4 | [`subject.md`](plan/subject.md) | cutout works on dogs, cars, anything | 1 |
| 5 | [`detail.md`](plan/detail.md) | finer dots on a face, dog or cat head | 2, 4 |
| 6 | [`follow.md`](plan/follow.md) | the dot grid moves with the subject | 5 |
| 7 | [`body-shape.md`](plan/body-shape.md) | depth from the subject, not from brightness | 2, 4 |

- The overnight run does plans 4 to 7 before 2b, on today's layout. Claude updates 2b afterwards.
- Plans 1 to 3 work on any video already. Turn the cutout off with `matte.level=0` for subjects that are not people until
  plan 4 is done.
- Lock golden hashes for `PFX-halftone` only after plan 2, which shifts a few bytes by rounding.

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
