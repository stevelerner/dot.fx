# Plan: dots that move with the person

**Goal.** The dot grid travels with the head, so the person looks made of dots
instead of sliding behind a screen.

**Evidence.** On 4 seconds of `model.mp4` the head moves about 7 px per frame.
Distance each candidate drifted from the picture per frame (median):

| Follow the... | Drift | Cost |
|---|---|---|
| face box | 1.4 px | 9 ms, already paid by face detail |
| neck joint | 4.8 to 5.3 px | 59 ms |
| centre of the person mask | 15 px | 12 ms |

So follow the face box. The visual result is not tried yet.

**Limits of this version.** The whole grid moves together, so raised arms still
slide, and so does the background: keep the matte on. It does not grow when the
person comes closer. Giving every body part its own motion is a later plan.

New setting: `ccball.follow`, slot `p[26]`, exactly 0 or 1, default 0.
Needs `matte_face` from `face-detail.md`.

## Step 1: build it

Files: `dotpipe/dotpipe.c`, `core/metal_fx.m`. No shader changes: the kernels
already use `ox` and `oy`.

- Add the key, default and check, next to `face_detail`.
- Call `matte_face` when `p[25] > 0` OR `p[26] > 0`, once per frame. Set
  `lp.fr` only when `p[25] > 0`, so `follow` alone never splits dots.
- Keep a separate static follow point, cleared when `frame == 0`.
  - First face: use its centre.
  - Later: `d` is the distance to the new centre,
    `k = d / 3` limited to 0.25..1, and `point += k * (centre - point)`. This
    calms small jitter without lagging behind real movement.
  - No face: leave the point where it is. Never jump back to 0.
- `ox = x - ceilf(x / pitch) * pitch`, and `oy` likewise with `y` and the row
  pitch. Both land in `(-pitch, 0]`, so the grid always covers the frame. Give
  the same `ox` and `oy` to both cell passes and the halftone kernel.
- Before any face is seen, `ox = oy = 0`.

**Check: new file `tests/look-10.sh`:**
- `follow=0` equals not setting it, byte for byte, over 10 frames.
- `follow=1` on flat grey (no face) equals `follow=0`.
- Take one `model.mp4` frame with a face (1.5 s). Make a second frame by
  shifting it right 5 px and down 3 px, repeating the edge pixels. Run the two
  as a stream with `--look-stack ccball`, pitch 16, halftone on, sway, relief
  and scatter off, `displace=0`. Shift output 1 by the same amount: around the
  face, its average difference from output 2 must be under half of what
  `follow=0` gives.
- `follow` of 0.5, 2 and nan are refused.
- Two runs over 10 frames are identical.

Then golden. **STOP. Claude reviews.** The user watches `follow` 0 and 1 side by
side, looking for shaking when the person stands still.
