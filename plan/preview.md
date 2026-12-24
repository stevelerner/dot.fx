# Plan: live preview

**Goal.** A window that loops a short clip through `dotpipe`. Save a text file
and the look updates on the next loop. No C code changes.

**Status.** Design only; not tried yet.

## Step 1: `tools/preview.sh`

New file, `#!/bin/bash`, executable. Follow the style of `looks/render.sh`.

Usage: `tools/preview.sh [-i input] [-s start] [-t seconds] settings.txt`
Defaults: `inputvideos/model.mp4`, start 0, 2 seconds.

`settings.txt` holds ordinary `dotpipe` flags. Lines starting with `#` are
ignored. Example:

```
# try size_max between 70 and 100
--look PFX-halftone
--look-set matte.level=0 ccball.size_max=85
```

Behaviour:
1. Read width, height and frame rate with `ffprobe`, as `looks/render.sh` does.
2. Decode the chosen seconds once to a raw RGB24 file in a `mktemp -d` folder,
   and save its first frame separately. Remove the folder on exit with `trap`.
   Raw video takes about 80 MB per second at 720x1280: refuse `-t` over 10.
3. Loop: when the settings text differs from last time, test it on the single
   frame. If `dotpipe` fails, print its error once and keep the last good
   settings. If there are none yet, exit non-zero.
4. Send the clip through `dotpipe` with the good settings. The whole loop's
   output goes to one player, so the window stays open:
   `ffplay -loglevel error -f rawvideo -pixel_format rgb24 -video_size WxH -framerate R -i -`
5. When the player closes, the script must end, not keep looping.

Split the settings into words with `set -f` on, so `*` is not expanded. Never
use `eval`. If the environment variable `PLAYER` is set, use that command
instead of `ffplay`; the test needs it.

**Check: new file `tests/preview.sh`,** with no window opened:
- `PLAYER` that reads three 1-second loops (byte count) then exits: the script
  ends within 10 seconds, and all three loops are identical.
- Bad settings at the start: exits non-zero and shows `dotpipe`'s message.
- Settings changed to something bad during the run: output continues.
- Settings changed to another valid look during the run: output changes.
- The temporary folder is gone afterwards.

**STOP.** Then the user tries it with a real window.
