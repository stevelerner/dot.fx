# Plan: faster halftone

**Goal.** Compute each dot's colour and depth once per frame, not once per
pixel. Same picture. Halftone runs at about 20 fps today.

**Evidence.** Claude tried this design in a scratch copy: 20 to 123 fps, with
421 of 83 million bytes changed by rounding. Applying it to the older kernels
changed Lines slightly and would break golden, so **touch halftone only**.

## Step 1: make room

- `core/look.h`: `p[25]` becomes `p[28]`. In `dotpipe/dotpipe.c`, both
  `v < 25` become `v < 28`. In `core/metal_fx.m`, the three `q < 25` become
  `q < 28`.
- Both `LookP` structs in `core/metal_fx.m`: add floats `p25`, `p26`, `p27`
  after `p24`, and floats `fx`, `fy`, `fr`, `ox`, `oy` after `i3`. Same order in
  both. They stay 0 for now; later plans use them.

**Check:** `make -B && bash tests/look-08.sh | grep -v '^PASS'` prints no `FAIL`. STOP.

## Step 2: the per-dot pass

File: `core/metal_fx.m` only. First save the current build for comparison:
`cp dotpipe/dotpipe /tmp/dotpipe-before`

**2a. New kernel `look_halftone_cells`,** directly above `look_ccball_halftone`.
Buffers: 0 `src` (float4), 1 `cells` (float4, written), 2 `LookP`. One thread
per dot:

- `pitch` and `rowPitch` as in the halftone kernel.
- `cw = (int)ceil((float)p.w / pitch) + 1`, and `ch` likewise from `p.h` and
  `rowPitch`. Return if `tid >= cw * ch`.
- `ci = tid % cw`, `cj = tid / cw`
- `px = ((float)ci + 0.5f) * pitch + p.ox`, and `py` likewise with `rowPitch`
  and `p.oy`.
- Colour: move the halftone kernel's `sx`/`sy` lookup and its `p24` 3x3 average
  here unchanged.
- Relief: 0, or when `p14 > 0` and `p15 > 0` the existing
  `look_relief_brightness(...)` call clamped to 0..1, with
  radius `p.p14 * (float)p.w / 720.0f`.
- Write `cells[tid] = float4(colour, relief)`.

**2b. Halftone kernel reads it.**
- Add `device const float4 *cells [[buffer(3)]]` before the `tid` argument, and
  the same `cw` and `ch`.
- Subtract `p.ox` / `p.oy` before the divisions that give `ci` / `cj`. Add them
  to `px` / `py`.
- Skip the cell when `ci < 0`, `cj < 0`, `ci >= cw` or `cj >= ch`.
- Use `cells[cj * cw + ci]`: `.xyz` for the colour and `.w` for the clamped
  relief brightness. Delete the old lookup, average, relief call and any
  variable that is now unused.

**2c. Host.**
- Add the pipeline `pipe_look_halftone_cells` beside `pipe_look_ccball_halftone`
  in all three places.
- Add the buffer `ctx.look_cells`: allocate `(w + 2) * (h + 2) * 16` bytes where
  `matte_mask` is allocated, release it where `matte_mask` is released, and
  include it in both null checks that set `ctx.lw` and `ctx.lh`.
- Just before the long `setComputePipelineState:` line, when the stage is ccball
  and `lp.p21 > 0`: run the new kernel for all `cw * ch` dots, then bind
  `ctx.look_cells` at index 3. Compute the count with the same `+ 1` as the
  shader. Do not use `look_scratch`; glow uses it.

**Check:**

```sh
make -B && for t in 08 03 07; do bash tests/look-$t.sh | grep -v '^PASS'; done
ffmpeg -nostdin -v error -y -t 1 -i inputvideos/model.mp4 -f rawvideo -pix_fmt rgb24 /tmp/one.raw
for b in /tmp/dotpipe-before dotpipe/dotpipe; do
  time $b -w 720 -h 1280 --fps 30 --look PFX-halftone --look-set matte.level=0 < /tmp/one.raw > /tmp/$(basename $b).out
done
cmp -l /tmp/dotpipe-before.out /tmp/dotpipe.out | wc -l
```

Expect: no `FAIL`; the second run clearly faster; fewer than 5000 differing
bytes. Then run `bash tests/golden.sh` by itself. **STOP. Claude reviews.**
