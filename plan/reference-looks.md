# Plan: match the reference videos

Written by Claude, executed by Glimmer, reviewed by Claude. Status: not started. Nothing here has been run.

**Goal.** Get closer to the five reference videos: finer dots, finer lines, and the vertical shimmer we don't have yet.

| Part | What | Code? |
|---|---|---|
| A | Eight trial clips from existing settings | no |
| B | New stage `dashes` and preset `PFX-strings`: the shimmer | yes |
| C | Turn the winning trials into presets | later; Claude plans it after the picks |

A and B do not depend on each other. Neither needs `halftone.md`, and `halftone.md` still works after them.

The rules at the top of `halftone.md` apply (one step per session, run the check, paste the output, STOP, no commits),
except that Step B1 creates a test file.

## What the videos show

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

---

# Part A: trial clips

## Step A1: render

No code changes. Each command writes a 4-second clip to `outputvideos/probe-<name>.mp4`.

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

**STOP. The user watches.** `ref5` flashes: skip it if flashing light is a problem for you. Pick the best of `ref1` to
`ref5`, and `ref6` or `ref7`.

At 720 px wide these dots are only about 2 px across, so they may look rough. If so, the next trial is a larger input.

---

# Part B: the shimmer

**Idea.** Walk along each row of small cells and add up brightness. When the total passes one half, draw a dash and
subtract one. Bright areas get dashes close together, dark areas far apart. Every row starts the same way, so on smooth
areas the dashes line up into vertical strings. A small change in exposure moves every string, which gives the shimmer.

This is our own version. It should give strings like the videos, but that is a prediction, not a result. It is a new
stage, so no existing kernel changes.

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

## Step B1: the test

New file `tests/look-12.sh`, in the style of `look-08.sh` (numbers 09 to 11 belong to other plans). Use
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

## Step B2: the stage and its settings

**`core/look.h`:** add `LOOK_STAGE_DASHES = 21,` directly above `LOOK_STAGE_COUNT`.

**`dotpipe/dotpipe.c`:**
- `look_stage_id`: `"dashes"` returns `LOOK_STAGE_DASHES`.
- `look_set_stage`: a `case LOOK_STAGE_DASHES:` with the seven defaults.
- `look_apply_sets` and `look_anim_key_pi`: add all seven names with the slots above, only when the stage is `dashes`.
  In `look_apply_sets` the stage name is `names[k]`; in `look_anim_key_pi` it is `stage`.
- After the matte check at the end of `look_apply_sets`, add one loop over the `dashes` stages that checks every value
  with `isfinite` and the allowed range, and calls `die()` with a message starting `--look-set: dashes <name>`.

**`core/metal_fx.m`:** add this kernel directly below `look_diffuse`. Turn each line into a C string like its neighbours.

```c
kernel void look_dashes(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    /* One thread per row of cells. Leftover brightness is carried along
     * the row only, so on smooth areas dashes line up into strings. */
    float s = (float)p.w / 720.0f;
    int ch = max((int)floor(p.p2 * s + 0.5f), 1);
    if (tid >= (uint)((p.h + ch - 1) / ch)) return;
    float cw = max(p.p1 * s, 1.0f);
    int dh = clamp((int)floor(p.p3 * s + 0.5f), 1, ch);
    int y0 = (int)tid * ch;
    for (int y = y0; y < min(y0 + ch, p.h); y++)
        for (int x = 0; x < p.w; x++) dst[y * p.w + x] = float4(0.0f, 0.0f, 0.0f, 1.0f);
    float amp = p.p4 * s;
    float turn = (float)y0 / max(p.p5 * s, 1.0f) + p.p6 * (float)p.frame / 30.0f;
    float off = amp * sin(6.2831853f * turn);
    float ys = (float)y0 + 0.5f * (float)ch;
    int first = -(int)ceil(amp / cw) - 1;
    int last = (int)ceil(((float)p.w + amp) / cw) + 1;
    float carry = 0.0f;
    for (int i = first; i <= last; i++) {
        float xl = (float)i * cw + off;
        float4 c = look_sample(src, p.w, p.h, xl + 0.5f * cw, ys);
        float v = (0.299f * c.x + 0.587f * c.y + 0.114f * c.z) / 255.0f + carry;
        float on = (v >= 0.5f) ? 1.0f : 0.0f;
        carry = (v - on) * p.p0;
        if (on < 0.5f) continue;
        int xa = max((int)floor(xl + 0.5f), 0);
        int xb = min((int)floor(xl + cw + 0.5f), p.w);
        for (int y = y0; y < min(y0 + dh, p.h); y++)
            for (int x = xa; x < xb; x++) dst[y * p.w + x] = float4(255.0f, 255.0f, 255.0f, 1.0f);
    }
}
```

**Connect it.** Search for `pipe_look_ccball_sway`. Next to its declaration, `GETPIPE` and release lines, add the same
for `pipe_look_dashes`. Put this at the very start of the long `setComputePipelineState:` expression:

```c
(stages[k].stage == LOOK_STAGE_DASHES && ctx.pipe_look_dashes) ? ctx.pipe_look_dashes :
```

Nothing else in the dispatch changes. It starts one thread per pixel, and the extra threads return at once.

**Check:** `make -B && bash tests/look-12.sh`. Only test 9, the preset, may FAIL. STOP.

## Step B3: the preset

File: `dotpipe/dotpipe.c` only. In `look_load_new_preset`, directly above the `PFX-matrixscan` block:

```c
if (strcmp(name, "PFX-strings") == 0) {
    /* Wavy vertical strings of small dashes (plan/reference-looks.md). */
    look_set_stage(stages, names, n, "exposure");
    look_set_stage(stages, names, n, "dashes");
    look_set_stage(stages, names, n, "tint");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "qca");
    stages[0].p[0] = 0.5f;
    stages[1].p[4] = 6.0f;                          /* wave_amp */
    look_stage_t *ti = &stages[2];
    ti->p[0] = 0.0f; ti->p[1] = 10.0f;  ti->p[2] = 0.0f;
    ti->p[3] = 0.0f; ti->p[4] = 255.0f; ti->p[5] = 0.0f;
    stages[3].p[0] = 10.0f; stages[3].p[1] = 10.0f;  stages[3].p[2] = 0.2f;
    stages[4].p[0] = 20.0f; stages[4].p[1] = 250.0f; stages[4].p[2] = 0.6f;
    stages[5].p[0] = 30.0f; stages[5].p[1] = 500.0f; stages[5].p[2] = 1.0f;
    stages[6].p[0] = 100.3f;
    return 1;
}
```

At the end of the animation table in `look_load_preset_anims`:

```c
{ "PFX-strings", "exposure", "exposure", "posterize(10,wiggle(10,0.2,131))" },
```

That moves the strings about 10 times a second while brightness changes by only about 15%. The videos flash hard at this
speed (about 9.6 times a second), which can trigger seizures. **Do not raise the 0.2.**

**Check** (run golden on its own; it takes about 3.5 minutes):

```sh
make -B && for t in 12 03 07; do bash tests/look-$t.sh | grep -v '^PASS'; done
bash tests/golden.sh
```

Expect no `FAIL`, and golden the same as the baseline in `HANDOFF.md`. Never run `golden.sh --update`.
**STOP. Claude reviews the diff.**

## Step B4: clips

```sh
P="--look PFX-strings"
tools/probe4s.sh str1 - $P --look-set dashes.wave_amp=0
tools/probe4s.sh str2 - $P
tools/probe4s.sh str3 - $P --look-set dashes.carry=0.97
tools/probe4s.sh str4 - $P --look-set exposure.exposure=-0.5
```

| Clip | Shows |
|---|---|
| `probe-str1.mp4` | strings bent by the picture only |
| `probe-str2.mp4` | plus the added wave: the preset |
| `probe-str3.mp4` | more dashes in dark areas |
| `probe-str4.mp4` | darker, so strings are further apart |

**STOP. The user picks.** Compare with `lines and vertical waves.mp4` at 0-1.5 s. `str1` against `str2` matters most:
the Waves look deliberately has no added wave, so you may prefer that here too.

---

# Part C: after the picks (Claude plans this)

- New presets from the winners. Approved looks and their golden hashes stay as they are.
- If flicker wins: a `pulse` stage placed before the dots, which repeats forever. The keyframes in `ref5` stop after 4 s.
  `pulse` counts 30 frames per second whatever `--fps` says, so 24 fps video would pulse 20% slow. Decide then whether to
  fix that.
- Faint colour drift on white dots, as in `lines and dots3.mp4` at 0-2.8 s.
- Separate dot width and height, only if `ref7` still looks wrong.
- Revisit `detail.md`: with dots 4 px apart the face is about 22 dots across instead of 11, so splitting them may not be
  needed.
- Revisit `halftone.md`: dots in the videos stay about the same size and change brightness. Halftone is a different look.
