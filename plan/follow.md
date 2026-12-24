# Plan: dots that move with the subject

**Goal.** The dot grid travels with the head, so the person looks made of dots
instead of sliding behind a screen.

**Evidence.** On 4 seconds of `model.mp4` the head moves about 7 px per frame.
Distance each candidate drifted from the picture per frame (median):

| Follow the... | Drift | Cost |
|---|---|---|
| face box | 1.4 px | 9 ms, already paid by face detail |
| neck joint | 4.8 to 5.3 px | 59 ms |
| centre of the person mask | 15 px | 12 ms |

So follow the face box for people. For anything else (`--subject any`), follow
Vision's general object tracker, starting from the cutout. The tracker and the
visual result are not tried yet.

**Limits of this version.** The whole grid moves together, so raised arms still
slide, and so does the background: keep the matte on. It does not grow when the
person comes closer. Giving every body part its own motion is a later plan.

New setting: `ccball.follow`, slot `p[26]`, exactly 0 or 1, default 0.
Needs `subject.md` and `detail.md`.

## Step 1: people

Files: `dotpipe/dotpipe.c`, `core/metal_fx.m`. No shader changes: the kernels
already use `ox` and `oy`.

- Add the key, default and check, next to `detail`.
- This step is for subject `person`. With `any`, `follow` does nothing yet.
- Call `matte_head` once per frame when `p[25] > 0`, or when `p[26] > 0` and the
  subject is `person`. Set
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

## Step 2: any subject

Files: `core/matte.m`, `core/matte.h`, `core/metal_fx.m`.

```c
/* Movement of the chosen subject since the last frame, px, y down.
 * 1 tracked, 0 no movement known (dx = dy = 0), -1 Vision failed. */
int matte_track(const uint8_t *rgb, int w, int h, int stride,
                const float *mask, float *dx, float *dy);
```

- Start: take the box around mask values over 0.5. Make a
  `VNDetectedObjectObservation` from it (0..1, y going UP) and a
  `VNTrackObjectRequest` from that. Return 0. An empty mask also returns 0.
- Every later frame: run the request through one `VNSequenceRequestHandler`
  that is kept for the whole clip, then set the request's
  `inputObservation` to the new result. The movement is the change of the box
  centre.
- Confidence under 0.3, or the box touches the picture's edge: drop the tracker,
  return 0, and start again from the mask on the next frame.
- `matte_begin_frame(0)` drops the tracker too. Release everything you create.

In `metal_look`, for subject `any` with `p[26] > 0`: get the mask even when the
matte is off, call `matte_track`, and add the movement to the follow point. Add,
never replace: restarting the tracker must not make the grid jump. The rest,
`ox` and `oy`, is the same as for people. Heads are not used here.

**Check,** added to `tests/look-10.sh`:
- `--subject any follow=0` equals `--subject any` without it, over 10 frames.
- `--subject any follow=1` over 10 frames of `model.mp4`: exits 0, two runs are
  identical, and the output differs from `follow=0`.
- `follow=1 --subject any` on flat grey equals `follow=0`.

Then golden. **STOP. Claude reviews.** The user watches the dog and car clips. A
car should hold best, since it does not change shape. A running dog's legs will
still slide.
