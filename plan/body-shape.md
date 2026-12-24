# Plan: depth from the body

**Goal.** Depth comes from brightness today, so a white wall bulges forward.
Use the cutout instead: high in the middle of the subject, falling to zero at
the outline, flat background. It works for whatever `--subject` finds: a car
gets a flat middle with rounded edges. No AI model to download.

**Status.** Design only; not tried yet. The cutout costs about 12 ms per frame,
already paid when the matte is on.

New setting: `ccball.body`, slot `p[27]`, 0 to 1, default 0. 0 is today's depth,
1 is all body shape. It needs relief on (`relief_amp > 0`).

## Step 1: height map

Files: `core/matte.m`, `core/matte.h`. Plain C, no Vision, no Metal:

```c
/* Rounded height from a subject mask. out holds
 * ((w + 7) / 8) * ((h + 7) / 8) floats, 0..1. 0 ok, -1 out of memory. */
int matte_height(const float *mask, int w, int h, float *out);
```

1. One value per 8x8 block: inside when the block's mean mask is over 0.5.
2. Distance from each inside block to the nearest outside block, in blocks,
   with a two-pass sweep: 1 for a side step, 1.414 for a diagonal. Outside is 0.
   The picture's edge does not count as outside, or a body cut off by the frame
   would curve away there. If nothing is outside, treat every distance as large.
3. `R = 60 * w / 720 / 8`, `t = min(distance / R, 1)`,
   `height = sqrt(1 - (1 - t) * (1 - t))`.
4. Smooth twice with a 3x3 average, repeating edge values.

**Check:** `make -B` with no warnings. STOP.

## Step 2: use it

Files: `dotpipe/dotpipe.c`, `core/metal_fx.m`.

- Add the key, default and 0..1 check (refuse nan), next to `follow`.
- Get the mask (`matte_mask`, either subject) when the matte is on OR a halftone stage has `p[27] > 0`,
  still once per frame. Turning on `body` must not turn on the matte.
- Buffer `ctx.look_height`, float, height-map size, handled like `look_cells`.
  Fill it before the commands are committed. Bind it to `look_halftone_cells` at
  index 3, always, even when off.
- Smooth over time to stop flicker: keep the previous map and use
  `0.5 * old + 0.5 * new`. Start fresh when `frame == 0` or the size changes.
- In `look_halftone_cells`, when `p27 > 0`, read the height at
  `(px, py)` with smooth (bilinear) sampling between block centres, then:
  `rel = mix(rel, height * (0.7f + 0.3f * rel), p.p27)`

**Check: new file `tests/look-11.sh`:**
- `body=0` equals not setting it, byte for byte, on a real frame.
- `body=1` on flat grey (no subject) equals `relief_amp` near 0 (0.001): the
  background is flat. If Vision fails on a blank image, STOP and report it.
- On a `model.mp4` frame (1.5 s) `body=1` differs from `body=0`.
- `body=1` with `matte.level=0` still shows dots in the background.
- `body=1 --subject any` on the same frame exits 0 and two runs are identical.
- `body` of -0.1, 1.1 and nan are refused.
- Two runs over 10 frames are identical.

Then golden. **STOP. Claude reviews.** The user compares `body` at 0, 0.5 and 1.
