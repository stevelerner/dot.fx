# Plan: finer dots on the face or head

**Goal.** Inside the face, each dot becomes four half-size dots. The face is
only about 11 dots across today. With `--subject any` (see `subject.md`) the
same happens on a dog's or cat's head.

A car has no head, so nothing is split. For finer dots there, make the whole
grid smaller with `ccball.pitch_px`; no code is needed.

**Evidence.** On 4 seconds of `model.mp4`, Apple's face finder found the face in
116 of 120 frames at 9 ms per frame. The drawing part and the animal head are
not tried yet.

New setting: `ccball.detail`, slot `p[25]`, exactly 0 or 1, default 0.
It does something only when `size_max > 0` and `pitch_px >= 4`.

## Step 1: find the face

Files: `core/matte.m`, `core/matte.h`. Add:

```c
/* Largest face in the frame: centre and box height in px, y down.
 * Returns 1 found, 0 no face, -1 Vision failed (message on stderr). */
int matte_face(const uint8_t *rgb, int w, int h, int stride,
               float *cx, float *cy, float *size);
```

- Copy the shape of `matte_mask`: same input buffer helper, same cleanup and
  error handling. Use `VNDetectFaceRectanglesRequest`.
- Vision's box is 0..1 with y going UP, so
  `cy = (1 - (origin.y + height / 2)) * h`.
- If building needs another Apple framework, STOP and say which.

**Then the head for `--subject any`.** Add, with the same arguments and results:
`int matte_head(...)`
- Subject `person`: just return `matte_face(...)`.
- Subject `any`: try `matte_face` first. If it finds nothing, run
  `VNDetectAnimalBodyPoseRequest`. From the first result use the nose, both eyes
  and the ear joints (`VNAnimalBodyPoseObservationJointName...` in `VNTypes.h`)
  that have confidence over 0.3. Fewer than two: return 0.
- Centre is the middle of the box around those joints. Size is 1.5 times the
  longer side of that box. Joint positions are 0..1 with y going UP.

All later steps call `matte_head`, never `matte_face` directly.

**Check:** `make -B` with no warnings. STOP.

## Step 2: setting and face tracking

Files: `dotpipe/dotpipe.c`, `core/metal_fx.m`.

- Add the named key, default and 0-or-1 check, next to `cell_avg`.
- In `metal_look`, when a halftone stage has `p[25] > 0`, call `matte_head` on
  the source frame, beside the existing `matte_mask` call. Treat -1 like a
  failed mask: abort the frame.
- Keep the last face in static variables. Clear them when `frame == 0`.
  - Found: centre is the new centre. Size is `0.7 * old + 0.3 * new`, or just
    the new size if there was no old one.
  - Not found: keep the old face for up to 10 frames, then drop it.
- Set `lp.fx`, `lp.fy` and `lp.fr = 0.8 * size` for the halftone stage;
  `fr = 0` means no face. `lp` is cleared for every stage, so set them after
  that `memset`.

**Check:** `make -B`, then `look-08` and `look-07` show no `FAIL`. STOP.

## Step 3: split the dots

File: `core/metal_fx.m`.

- Second buffer `ctx.look_cells2`, same size and handling as `look_cells`.
- When `fr > 0`, `p25 > 0` and the pitch is at least 4, run
  `look_halftone_cells` a second time into it, with a copy of `lp` whose `p0` is
  halved. Bind it at index 4 for the halftone kernel. Always bind something
  there, even when off.
- In the halftone kernel, a cell is split when its centre `(px, py)` is within
  `fr` of `(fx, fy)`. For a split cell, repeat the dot-drawing part for four
  sub-dots: index `(2*ci + sx, 2*cj + sy)`, sx and sy 0 or 1; pitch, row pitch
  and `half_cell` halved; colour and relief from the second buffer, with its own
  `cw` and `ch`. Skip indexes outside it. Use the sub-dot index for scatter and
  shimmer.
- An unsplit cell must follow exactly the old path.

**Check: new file `tests/look-09.sh`,** in the style of `look-08.sh`:
- `detail=0` equals not setting it, byte for byte, on a real frame.
- `detail=1` on a flat grey image (no face) equals `detail=0`.
- On a `model.mp4` frame with a face (1.5 s): output changes; at least 90% of
  the changed pixels lie within 1.5 face heights of the face. Use shading and
  sway off and no glow (`--look-stack ccball`).
- `detail` of 0.5, 2 and nan are refused.
- Two runs over 10 frames are identical.
- The same run with `--subject any` exits 0. If `inputvideos/dog.mp4` exists,
  `detail=1 --subject any` changes at least one of its first 60 frames; if the
  file is missing, print `SKIP` and carry on.

Then golden. **STOP. Claude reviews, the user watches a clip.** Look for the
border between small and large dots flickering.
