# Plan: `PFX-halftone`

Written by Claude, executed by Glimmer, reviewed by Claude.

**Goal.** Add a `--look` preset whose dots get bigger where the picture is
bright and smaller where it is dark. Today `PFX-matrix-dots` draws every dot
the same size and only changes its brightness.

## Rules for the executor

1. Do one step per session. Run its check, paste the raw output, then STOP.
2. Change only the files the step names. Never edit anything in `tests/`.
3. Do not read `core/metal_fx.m` or `dotpipe/dotpipe.c` whole. They are about
   300 KB together. Search for the quoted text, then read around it. Line
   numbers are from before step 1 and will shift.
4. Shader code in `core/metal_fx.m` lives inside C strings. Every shader line
   starts with `"` and ends with `\n"`.
5. In a shader, a function must be defined above the line that uses it. This
   plan needs no new helper functions. Do not add any.
6. Do not change the existing kernels, presets or golden hashes.
7. Do not commit, push or switch branches. The user does that.
8. If a check still fails after two fixes, STOP and paste the output.

Setup, once per boot (the tests need numpy):

```sh
python3 -m venv /tmp/dotfx-venv && /tmp/dotfx-venv/bin/pip install numpy
```

---

## Step 1: add five settings

They are stored and checked, but nothing draws with them yet.

| Slot | Name | Default | Allowed |
|---|---|---|---|
| `p[20]` | `size_min` | 15 | finite, >= 0, and <= `size_max` when `size_max` > 0 |
| `p[21]` | `size_max` | 0 (off) | finite, 0 to 100 |
| `p[22]` | `size_gamma` | 0.5 | finite, > 0 |
| `p[23]` | `ink_floor` | 0.55 | finite, 0 to 1 |
| `p[24]` | `cell_avg` | 1 | exactly 0 or 1 |

**`core/look.h`:** `float p[20];` becomes `float p[25];`

**`core/metal_fx.m`,** five small edits:
- Shader struct (line 923): `float p19; int i0;` becomes
  `float p19; float p20; float p21; float p22; float p23; float p24; int i0;`
- C struct (line 2323): `p18, p19; int i0` becomes
  `p18, p19, p20, p21, p22, p23, p24; int i0`
- The three loops with `q < 20` (lines 2432, 2452, 2489) become `q < 25`.

The two structs must keep the same fields in the same order.

**`dotpipe/dotpipe.c`,** five edits:
- Line 112: `return v < 20 ? v : -1;` becomes `return v < 25 ? v : -1;`
- Line 1826: `if (v < 20 &&` becomes `if (v < 25 &&`
- After the line `else if (strcmp(key, "shimmer") == 0) pi = 19;` add the same
  kind of line for `size_min` 20, `size_max` 21, `size_gamma` 22,
  `ink_floor` 23, `cell_avg` 24.
- After the line `stages[*n].p[19] = 0.0f;  /* shimmer amplitude ...` add the
  five defaults from the table.
- Directly ABOVE `if (sway_deg_seen[k] != sway_period_seen[k])` add the
  allowed-value checks. They must go above it: the code below it uses
  `continue`, which would skip them. Use `isfinite`, and `die()` with a message
  that starts `--look-set: ccball <name>`, for example
  `die("--look-set: ccball size_max must be in 0..100");`

**Check:**

```sh
make -B && bash tests/look-07.sh | grep -v '^PASS'; bash tests/look-08.sh | grep refused
```

Expect: no compiler warnings, nothing from `look-07`, and 16 lines that all
start with `PASS: refused`. Other `look-08` checks fail until steps 2 and 3.

**STOP.**

---

## Step 2: add the halftone kernel

File: `core/metal_fx.m` only.

**2a. Copy.** Copy the whole kernel `look_ccball_sway` (line 1513 to its closing
`"}\n"`). Paste the copy directly above `"kernel void look_ccball_contour(`.
Rename the copy `look_ccball_halftone`. Edit only the copy from here on.
Replace its opening comment with one or two lines saying the radius follows
cell tone and that it runs only when `p21 > 0`.

**2b. Before the loop:**
- Replace the `float rad = ...` line with
  `float half_cell = 0.5f * min(pitch, rowPitch);`
- Delete the `if (rad <= 0.0f) ...` line and the `bool crisp = ...` line.
- `float widen = rad + scatter;` becomes
  `float widen = half_cell * p.p21 / 100.0f + 0.5f + scatter;`
- In `float step = ...`, change `* 0.5f` to `* 0.25f`.
- Replace `float4 best = ...` with:

```c
float nextZ = -1e9f;
float3 best = float3(0.0f), next = float3(0.0f);
float bestA = 0.0f, nextA = 0.0f;
```

**2c. Colour of a cell.** Replace `float4 col = src[sy * p.w + sx];` with:

```c
float3 col = src[sy * p.w + sx].xyz;
if (p.p24 > 0.5f) {
    col = float3(0.0f);
    for (int ty = -1; ty <= 1; ty++) for (int tx = -1; tx <= 1; tx++)
        col += look_sample(src, p.w, p.h, px + (float)tx * pitch / 3.0f, py + (float)ty * rowPitch / 3.0f).xyz;
    col /= 9.0f;
}
```

Leave the depth, rotation and scatter code that follows it as it is.

**2d. Drawing a dot.** Replace everything from `float r = sqrt(ddx * ddx ...`
to the end of the loop body (the `if (z > bestZ ...)` line) with:

```c
float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
float t = lum;
if (keyOn) {
    float kt = clamp((lum - p.p12) / (p.p13 - p.p12), 0.0f, 1.0f);
    t *= kt * kt * (3.0f - 2.0f * kt);
}
t = clamp(t, 0.0f, 1.0f);
if (t <= 0.0f) continue;
float rad = half_cell * mix(p.p20, p.p21, pow(t, p.p22)) / 100.0f;
float dist = sqrt(ddx * ddx + ddy * ddy);
float alpha = clamp(rad - dist + 0.5f, 0.0f, 1.0f) * clamp(t / 0.04f, 0.0f, 1.0f);
if (alpha <= 0.0f) continue;
float r = min(dist / max(rad, 1e-3f), 1.0f);
float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));
float ink = mix(p.p23, 1.0f, t) * shade;
if (p.p19 > 0.0f) ink *= look_shimmer_factor(ci, cj, p.frame, lum, p.p19);
float3 dot_col = min(col * (ink / max(lum, 1e-3f)), 255.0f);
if (z > bestZ + 1e-6f) {
    nextZ = bestZ; next = best; nextA = bestA;
    bestZ = z; best = dot_col; bestA = alpha;
} else if (z > nextZ + 1e-6f) {
    nextZ = z; next = dot_col; nextA = alpha;
}
```

**2e. After the loop,** `dst[tid] = best;` becomes:

```c
dst[tid] = float4(best * bestA + next * nextA * (1.0f - bestA), 1.0f);
```

**2f. Connect it.** Search for `pipe_look_ccball_sway`. Next to each of the
first three uses (the declaration, `GETPIPE`, and the release line) add the
same line for `pipe_look_ccball_halftone`. The fourth use is the long
`setComputePipelineState:` line. Put this at the very start of its expression,
before the `p[16]` test:

```c
(stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[21] > 0.0f && ctx.pipe_look_ccball_halftone) ? ctx.pipe_look_ccball_halftone :
```

**Check:**

```sh
make -B && bash tests/look-08.sh | grep -v '^PASS'
```

Expect exactly one `FAIL`, saying `unknown preset`. The preset comes in step 3.
If you see `Metal unavailable`, the shader did not compile: the real error is
printed above that line.

**STOP.**

---

## Step 3: add the preset

File: `dotpipe/dotpipe.c` only.

Copy the whole `if (strcmp(name, "PFX-matrix-dots") == 0) { ... }` block
(line 835). Paste the copy directly below it. In the copy:
- change the name to `PFX-halftone`
- replace the long comment with `/* PFX-matrix-dots with dot size following tone. */`
- add these lines just before `look_set_stage(stages, names, n, "matte");`

```c
cc->p[20] = 15.0f; cc->p[21] = 95.0f;   /* size_min, size_max */
cc->p[22] = 0.5f;  cc->p[23] = 0.55f;   /* size_gamma, ink_floor */
cc->p[24] = 1.0f;                       /* cell_avg */
stages[7].p[0] = 100.3f;                /* qca: less colour fringe */
```

Do not add it to the animation table.

**Check** (golden takes about 3.5 minutes; run it on its own):

```sh
make -B && for t in 08 03 07; do bash tests/look-$t.sh | grep -v '^PASS'; done
bash tests/golden.sh
```

Expect no output from the loop, then the same golden result as the baseline
taken before step 1 (see `HANDOFF.md`): normally `golden: 153 of 153 match`.
Never run `golden.sh --update`.

**STOP. Claude reviews the diff here.**

---

## Step 4: render the comparison clips

No code changes. Each command writes a 4-second clip to `outputvideos/`.

```sh
D="--look PFX-matrix-dots --look-set matte.level=0"
S="ccball.size_min=15 ccball.size_max=95"
tools/probe4s.sh A - $D
tools/probe4s.sh B - $D $S ccball.cell_avg=0
tools/probe4s.sh C - $D $S ccball.cell_avg=1
tools/probe4s.sh D - --look PFX-halftone --look-set matte.level=0
```

| Clip | Shows |
|---|---|
| `probe-A.mp4` | today's Dots |
| `probe-B.mp4` | dot size follows tone, smooth edges |
| `probe-C.mp4` | B, plus tone averaged across each dot |
| `probe-D.mp4` | C, plus less colour fringe: the full preset |

**STOP. The user picks a winner.**

---

## Later (not for the executor yet; Claude plans these after the pick)

- **Tune:** in a test frame the brightest skin came out as mostly full-size
  dots with strong glow. First dials to try: `size_gamma` 0.5 to 1.0, then the
  second and third glow.
- **Lock:** golden hashes for the preset, a run script, README entry.
- **Next looks:** 45-degree or hex grid; 2x render for finer dots.
- **Open:** which commercial plugin or clip is the target? A still would set
  dot size, spacing and glow.
