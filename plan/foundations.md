# Plan: safer, easier code

Written by Claude, executed by Glimmer, reviewed by Claude. Status: Part A done. Parts C and D are replaced by steps
T1 to T5 in `PLAN.md`: do not follow them here.

**Goal.** Get most of what a move to Rust would give, without a rewrite. No look changes in Parts A, B or C.

| Part | What | When |
|---|---|---|
| A | A test build that catches memory bugs | any time; best before `halftone.md` |
| B | Effects move from C strings to `.metal` files | after `halftone-speed.md`, before `subject.md` |
| C | Settings get names instead of slot numbers | after B |
| D | Fix the wrong slots found while planning | after C; one needs your eyes |

**Why this order.** `halftone.md` and `halftone-speed.md` quote today's code, so B and C would break them. After C, Claude
updates `subject.md`, `detail.md`, `follow.md` and `body-shape.md` to the new layout. Do not start those before that.

The rules at the top of `halftone.md` apply: one step per session, run the check, paste the output, STOP, no commits.
Counts and line numbers are from 2026-12-26 and will shift.

---

# Part A: catch memory bugs

## Step A1: `make sanitize`

Files: `Makefile`, `.gitignore`.

- New target `sanitize` builds `dotpipe/dotpipe-san` from the same sources and frameworks as `dotpipe`, with `-O1 -g
  -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=all` in place of `-O2`. Keep `-Wall -Wextra
  -Werror`.
- Put the source list in one variable that both targets use.
- The `dotpipe` rule does not list `look.h`, `crt.h`, `vhs.h` and `bluenoise64.h`, so plain `make` can miss an edit to them.
  Add them.
- `clean` also removes the new binary and its `.dSYM` folder. Ignore both in git.

**Check:** `make -B && make sanitize && ls -l dotpipe/dotpipe dotpipe/dotpipe-san`. Then `touch core/look.h && make` must
rebuild. STOP.

## Step A2: `tests/sanitize.sh`

New file. Style of the other tests: source `tests/lib.sh`, print `PASS:` or `FAIL:` lines, exit 1 on any failure.

- Run `make sanitize` first. Never overwrite `dotpipe/dotpipe`.
- Input: 3 raw RGB24 frames of a gradient that moves, generated with Python (use `find_python`).
- Cases: every flag set in `tests/recipes.txt`, and every `--look` preset. Take preset names from
  `tests/golden.sha256`: lines starting `look-`, prefix removed, skipping a name ending in `90` when the same name
  without `90` is also listed.
- Run each case at 320x240 and at 321x241. Odd sizes are where edge mistakes show.
- PASS means exit code 0, the expected number of bytes, and no `ERROR: AddressSanitizer` or `runtime error:` on stderr.
  Vapor writes extra frames; for it, only require a nonzero multiple of the frame size.
- On FAIL, print the case and the first 15 lines of stderr.
- Also check that the test itself works: compile a five-line C program that reads past an array with the same flags, and
  PASS only if it is caught.

**Check:** `bash tests/sanitize.sh`. Do not fix anything it finds. Paste every FAIL and STOP: each one is a real finding for
Claude to plan.

This covers the C and Objective-C side only. It cannot see mistakes inside GPU code.

---

# Part B: effects in `.metal` files

About 2,600 lines in five C strings become five files, stored inside the program at build time. Users still get one
binary. The method compares the exact text sent to Metal before and after, so nothing is retyped by hand.

| C string | New file |
|---|---|
| `kMSL` in `core/metal_fx.m` | `core/metal_fx.metal` |
| `fx_crt_msl()` | `core/fx_crt.metal` |
| `fx_stream_msl()` | `core/fx_stream.metal` |
| `fx_vhs_msl()` | `core/fx_vhs.metal` |
| `matte_msl()` | `core/matte.metal` |

## Step B1: write out the exact text

File: `core/fx_common.m`, function `fx_common_compile_library`.

If the environment variable `DOTFX_DUMP_MSL` is set, write `msl`, byte for byte, to `$DOTFX_DUMP_MSL/<what>.metal` before
compiling. If the file cannot be written, print an error and carry on. Unset: no change.

**Check:** `mkdir -p /tmp/msl-before`, then run enough effects to load all five: one look with the matte on, plus the
`vintage`, `engravevap` and `swarm` recipes. All five files must exist: `metal_fx`, `fx_crt`, `fx_stream`, `fx_vhs`,
`matte`. STOP.

Keep `/tmp/msl-before` until Part B is finished.

## Step B2: switch over the smallest one

Files: `core/matte.m`, new `core/matte.metal`, `Makefile`.

1. `cp /tmp/msl-before/matte.metal core/matte.metal`. Do not type or tidy it.
2. Replace the string in `core/matte.m` with:

   ```c
   #pragma clang diagnostic push
   #pragma clang diagnostic ignored "-Wc23-extensions"
   static const unsigned char kMatteMSL[] = {
   #embed "matte.metal"
       , 0
   };
   #pragma clang diagnostic pop
   ```

   `matte_msl()` returns `(const char *)kMatteMSL`.
3. Add the `.metal` file to the `dotpipe` rule's list, so an edit triggers a rebuild.

`#embed` needs a recent compiler. A small trial worked with Apple clang 21 using this project's flags; older ones may
not have it. The pragma means no build script changes.

**Check:** build, dump again to `/tmp/msl-after`, `cmp /tmp/msl-before/matte.metal /tmp/msl-after/matte.metal` prints
nothing, and `bash tests/look-07.sh` passes. STOP.

## Step B3: the other four

One file per session, smallest first: `fx_vhs`, `fx_crt`, `fx_stream`, `metal_fx`. Same method and same check.

Comments that sit between the string lines in C are not part of the text, so they would be lost. List them before
deleting the string (`awk '!/^[[:space:]]*"/'` over that range) and paste the list. Do not put them in yet.

**After the last one:** all five files `cmp` clean, `bash tests/golden.sh` matches the baseline in `PLAN.md`, and
`bash tests/sanitize.sh` passes. STOP.

## Step B4: tidy up

- Put the listed comments back, in the `.metal` files.
- Update the text that says effects live in C strings or `.m` files: `AGENTS.md` and `PLAN.md`.
- Keep `DOTFX_DUMP_MSL`, with one line about it in `tools/TOOLS.md`.

**Check:** `bash tests/golden.sh` matches the baseline. STOP. Claude reviews.

---

# Part C: names instead of slot numbers

Today `p[14]` means "relief radius" in one place and nothing says so. There are about 700 numbered uses in
`dotpipe.c` and 220 in the GPU code.

## Step C1: one shared list

New file: `core/look_params.h`. Only `#define`, `enum` and comments, because both C and Metal read it.

- `LOOK_NPARAMS`: the current size of `look_stage_t.p` (28 after `halftone-speed.md`).
- One enum constant per used slot, prefixed by its stage, value equal to today's slot, with a comment giving unit and range:
  `CC_PITCH_PX = 0, CC_SIZE = 1, CC_SHADING = 2, CC_DISPLACE = 3, CC_PROPERTY = 4, CC_SCATTER = 5, CC_COLORING = 6,
  CC_CONTOUR_AMP = 7 ...`, `SCAN_SPEED = 0, SCAN_THICKNESS = 1, SCAN_INTENSITY = 2, SCAN_MODE = 3, SCAN_WIDTH = 5`,
  `SPARKLE_PITCH = 0, SPARKLE_PROB = 1, SPARKLE_GAIN = 2`, and so on.
- **The GPU code decides what a slot means.** Read each `case` in `look_stage` and the separate glow, tint, diffuse and
  composite kernels. Do not copy meanings from the name lookups in `dotpipe.c`: some of those are wrong (Part D).
- `core/look.h` includes it and uses `LOOK_NPARAMS` for the array size.

**Check:** builds. Paste the whole header and STOP. Claude checks it before anything uses it.

## Step C2: the C side

File: `dotpipe/dotpipe.c`, about 700 uses. One group per session: stage defaults, then each preset builder function, then the
range checks after `look_apply_sets`.

Replace only the number inside the brackets, using the stage that line works on. Leave a computed index (`p[pi]`) alone.

**Check, exact:** names compile to the same numbers, so the compiled code must not change by one byte. Before each session:

```sh
cc -arch arm64 -mmacosx-version-min=14.0 -std=c99 -O2 -Icore -c -o /tmp/before.o dotpipe/dotpipe.c
```

Same command to `/tmp/after.o` afterwards, then `cmp /tmp/before.o /tmp/after.o` prints nothing. STOP.

## Step C3: the GPU side

Files: `core/metal_fx.metal`, `core/metal_fx.m`.

1. Embed the shared list ahead of the effects, in the same array: `#embed "look_params.h"`, a line with a comma,
   `#embed "metal_fx.metal"`, then `, 0`. Make the first line of `metal_fx.metal` `#line 2 "metal_fx.metal"`, so error
   messages keep the right line numbers.
2. In the Metal `LookP` and its C twin, `p0 ... p27` become `float p[LOOK_NPARAMS]`. Every other field keeps its place.
3. `p.p14` becomes `p.p[CC_RELIEF_R]`, using the stage of the `case` or kernel it is in.
4. The loops that walk from `&lp.p0` become plain copies of the array.

**Check:** `bash tests/golden.sh` matches the baseline, `tests/look-01.sh` to the newest `look-*.sh` pass, and
`grep -nE 'p\.p[0-9]' core/metal_fx.metal` prints nothing. STOP. Claude reviews.

---

# Part D: fix the wrong slots

`dotpipe.c` translates setting names to slots in **two** places that disagree: `look_apply_sets` for `--look-set`, and
`look_anim_key_pi` for animations. Compared with what the GPU code reads:

| Setting | GPU reads | `--look-set` | Animation |
|---|---|---|---|
| `scan.speed` | 0 | 0 | **2** |
| `scan.mode` | 3 | 3 | **1** |
| `scan.width` | 5 | 5 | **1** |
| `sparkle.pitch` | 0 | 0 | **1** |
| `sparkle.gain` | 2 | **3** | **3** |
| `rowtear.amount` | 0 | 0 | **6** |
| `radialblur.amount` | 0 | 0 | **6** |
| `bands.slant` | 5 | **not accepted** | 5 |

Found by reading, not by running. There may be more.

**This has touched an approved look.** `PFX-transition` animates `radialblur.amount` from 0 to 30 at frame 90, but writes the
wrong slot, so that blur seems never to have appeared.

## Step D1: tests first

New file `tests/look-params.sh`. For each row: set the value with `--look-set`, and check that the output differs from the
default. Animate the same setting and check that the output changes over time. Give each stage values that make it visible (for
example `scan.intensity` above 0). Today's wrong rows must FAIL. Paste the output and STOP.

## Step D2: one table

File: `dotpipe/dotpipe.c`. One table of stage, setting name and slot constant from `look_params.h`. Both functions use it.

- A name that does not belong to the stage is an error, not a guess. List every combination used by the presets, `tests/`,
  `looks/` and `run-scripts-dotpipe/` first, and make sure each is still accepted.
- Plain slots such as `p14`, text values such as `bands.mode=add`, and all range checks work as before.
- **Remove the `PFX-transition` `radialblur` line for now.** It has no effect today, and with the fix it would change an
  approved look.

**Check:** `tests/look-params.sh` passes, `bash tests/golden.sh` matches the baseline. STOP.

## Step D3 (user): choose the transition

Glimmer renders `PFX-transition` twice, with and without the blur line. You pick. If you want the blur, that look's two golden
hashes are updated after your approval, and no others.

---

# Not in this plan

- **Linux.** Metal exists only on Apple systems, so Linux would need a second version of every effect, or a move to a GPU
  layer that works on both. The person cutout uses Apple's Vision and would need replacing too. Parts B and C help either
  way: the effects end up in their own files, with one list of settings.
