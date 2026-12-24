# Plan: any subject, not only people

**Goal.** The cutout finds only people today, so with it on, a dog or a car
fades out with the background. Add `--subject person|any`. Later plans (detail,
follow, body shape) use the same choice.

**Status.** Apple's class names and versions below were checked in the SDK, and
all work on macOS 14, our minimum. How fast and steady the general cutout is on
video is NOT known. Step 2 measures it before anything is built on top.

**Never changes:** `person` is the default and must give today's output, byte
for byte.

## Step 0 (user): test clips

Put two short clips, 3 to 10 seconds, in `inputvideos/` as `dog.mp4` and
`car.mp4`. Git ignores them. Best: one main subject, moving, not cut off.

## Step 1: the general cutout

Files: `core/matte.m`, `core/matte.h`, `core/metal_fx.m`, `dotpipe/dotpipe.c`.

**The flag.** `--subject person` or `--subject any` in `dotpipe.c`, parsed like
the other `--look-...` flags. Anything else, or a missing value, is an error.
Using it without `--look` or `--look-stack` is also an error. Add it to the
usage comment at the top of the file. Pass it on once, before the first frame.

**New in `matte.h`:**

```c
enum { MATTE_PERSON = 0, MATTE_ANY = 1 };
void matte_set_subject(int subject);  /* default MATTE_PERSON */
void matte_begin_frame(int frame);    /* frame 0 clears all tracking memory */
```

Call `matte_begin_frame(frame)` at the start of `metal_look`, after its argument
checks.

**`matte_mask` when the subject is `any`.** Same arguments, same meaning of the
result. Leave the person code path as it is.
1. Run `VNGenerateForegroundInstanceMaskRequest` on the same input buffer.
2. The result is one `VNInstanceMaskObservation`. Its `instanceMask` is a small
   8-bit picture where 0 is background and 1, 2, 3... are separate objects. It
   is NOT retained: do not release it.
3. Choose one object:
   - No object chosen before: the one with the most pixels.
   - Otherwise: the one that overlaps last frame's chosen object most, where
     overlap is shared pixels divided by combined pixels. If the best overlap is
     under 0.1, treat the subject as missing in this frame.
   - Remember the chosen object's pixels for the next frame. Start over if the
     small picture changes size.
4. Get its smooth mask with
   `generateScaledMaskForImageForInstances:fromRequestHandler:error:`, using the
   same request handler. This one IS retained: release it. Accept the same two
   pixel formats the person path accepts, and copy it out the same way.
5. Missing, or no objects found: this is not an error. Reuse the last mask for
   up to 10 frames. After that return an all-zero mask, forget the chosen
   object, and pick the largest again when objects return.
6. A real Vision error still returns -1.

**Check: new file `tests/subject.sh`,** in the style of `look-07.sh`:
- `--subject person` equals no flag, byte for byte, on 10 frames of `model.mp4`
  with `PFX-matrix-dots`.
- `--subject any` runs on the same frames, and two runs are identical.
- `--subject any` on a flat grey picture exits 0.
- `--subject cat`, `--subject` with no value, and `--subject any` without a look
  all exit non-zero.
- With `matte.level=0`, `any` equals `person`.

Then golden. **STOP. Claude reviews.**

## Step 2: measure before going on

With `MATTE_DEBUG=1` set, print one line per frame to stderr:
`matte f=N ms=T objects=K overlap=O area=A held=H`
(time for the cutout, objects found, overlap with last frame, share of the
picture covered 0..1, and 1 when an old mask was reused). Print nothing
otherwise. Follow how `SWARM_DEBUG` is done.

Run `PFX-halftone --subject any` on `dog.mp4`, `car.mp4` and `model.mp4`. Render
all three and report, for each clip: median and slowest `ms`, median and lowest
`overlap`, and how many frames were `held`.

**STOP. Do not continue.** The user watches the clips and Claude reads the
numbers. What we are looking for:

| Sign | Likely next move |
|---|---|
| outline shimmers, overlap often under 0.8 | smooth the mask over time |
| wrong object picked | let the user give a starting point |
| over about 50 ms per frame | run the cutout every second frame |
| steady and fast enough | go on to `detail.md` |
