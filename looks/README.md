# Looks

Every look is a Metal kernel run through `dotpipe --look`. ffmpeg only
decodes and encodes. No ffmpeg filter does look work.

## Looks picked

| Look | Built from |
|---|---|
| `PFX-dots-small` | `PFX-halftone`, pitch 4 px, exposure gamma 1.5, `ccball.follow=1`, glow 2/3 intensity 0.5/0.6, pulse depth 0, `matte.level=0` |
| `PFX-dots-medium` | `PFX-halftone`, pitch 6 px, exposure gamma 1.5, `ccball.follow=1`, glow 2/3 intensity 0.5/0.6, pulse depth 0, `matte.level=0` |
| `PFX-dots-large` | `PFX-halftone`, pitch 8 px, exposure gamma 1.5, `ccball.follow=1`, glow 2/3 intensity 0.5/0.6, pulse depth 0, `matte.level=0` |
| `PFX-lines-fine` | `PFX-matrix-x`, pitch 2 px (rows 4 px apart), `matte.level=0` |
| `PFX-strings` | exposure 0.5, dashes (cell 3x3, dash_h 2, wave_amp 6), tint (0,10,0) to (90,255,60), glow x3 (0.2/0.6/1.0), qca 100.3; flicker `wiggle(10,0.07,131)` |
| `PFX-strings-hot` | `PFX-strings`, tint white (130,255,90), glow x3 (0.4/0.7/1.0) |
| `PFX-glow-strings` | `PFX-dots-small` exactly, plus a `behind` stage last; the background is `PFX-strings` |

`--look-glow <x>` (0..4, default 1) multiplies the intensity of every glow layer in the look.
`--look-auto on|off` (default `on` with `--look`, `off` with `--look-stack`) measures how bright the video is and levels bright video before the look. Dark video is left alone. After a cut it settles in about 2 seconds.
`--look-trails <0-1>` (default 0, off) leaves a glowing copy of moving dots behind that fades out; parts that stand still do not change. It takes its colour from the look and works on every look. `trail.level` is the strength (0..1) and `trail.fade` is how many seconds until a trail is down to a tenth (0.05..10, default 1). Example: `--look-trails 1 --look-set trail.fade=2`.
`--look-color <name or 0..360>` sets the colour of every look, with trails too: `grey` (same as `gray`, `bw`), `red`, `amber`, `green`, `cyan`, `blue`, `purple`, `pink`, or degrees on the colour wheel (0 red, 120 green, 240 blue). Brightness, glow and white highlights stay; only the colour changes. Without it a look keeps its own colour. `--look-set color.sat=` makes it paler (0 grey to 1 full).

## Behind settings

Settings of `behind` (`PFX-glow-strings`):

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `gain` | 1.1 | 0..4 | brightness of the person |
| `level` | 0.6 | 0..2 | brightness of the background |
| `halo` | 1.1 | 0..4 | strength of the glow around the person |
| `halo_r` | 28 | 0..200 | its radius, px at 720 wide |
| `inside` | 0.7 | 0..1 | how much of the glow also lies on the person |
| `mask_lo` | 0.5 | 0..1 | cutout: below this is background |
| `mask_hi` | 0.85 | 0..1, lo < hi | cutout: above this is person |

## T1 to T7

Shared stack: `curves -> exposure -> [edges] -> ccball -> tint -> glow x3 -> qca`.
Curves: (0,0), (0.31,0.31), (0.69,0.84), (1,1); blue mid bump +0.06. Ccball: pitch 3.6, size 110, shading -50, displace 58, brightness, scatter 0, Crisp. Glow: 20%/10/0.7, 40%/300/1.0, 60%/600/1.3. Tint amount 1.0 throughout.

| Preset | Exposure (offset, gamma) | Extra stage | Tint black to white | QCA |
|---|---|---|---|---|
| T1 green | 0.5 (0, 1) | — | (0,15,0) to (170,255,170) | 101.5 |
| T2 ice | 0.5 (0, 1) | — | (0,15,30) to (168,240,255) | 101.5 |
| T3 outline | 0.5 (0, 1) | edges amount 0.4 before ccball | (0,15,30) to (168,240,255) | 101.5 |
| T4 blue | 0.5 (0, 1) | — | (0,15,30) to (140,200,255) | 100.8 |
| T5 dots-only | 0.5 (-0.1, 1) | — | (0,0,60) to (140,220,255) | 100.3 |
| T7 olive | 0.5 (0, 1) | — | (25,30,10) to (170,200,140) | 101.5 |

T6: curves, exposure 0.5, ccball (110, -50, displace 58, brightness, Crisp), tint green (0,15,0) to (170,255,170), glow 20%/10/0.7, 40%/300/1.0, 60%/600/1.3. No qca, no diffuse.
T6dash: exposure 0.5, ccball (110, -50, displace 100, saturation, Medium), diffuse (error 0.7, green palette), tint green, glow 20%/50/0.7, 40%/300/0.7, 60%/600/0.4. No qca.
T6diffuse: the T6 stack with diffuse (error 0.7, green palette) before tint.
T6dim: the T6dash stack with a dimmer tint, (0,8,0) to (140,230,150).

## PFX presets (17)

`PFX-transition`, `PFX-red`, `PFX-pink`, `PFX-chromatic`, `PFX-trippy`,
`PFX-bluehologram`, `PFX-bluehologram-glitch`, `PFX-bluedisplace`,
`PFX-classicdisplace`, `PFX-matrixglitch`, `PFX-corrupt`, `PFX-modulation`,
`PFX-chromaticmod`, `PFX-hyperdrive`, `PFX-matrixparticle`,
`PFX-glitchycolor`, `PFX-data`.

## Tables and seq files

`sh looks/table.sh <table> <input> <output>` renders a sequence table to one mp4.
Lines are `start end treatment colour [strobe]`; treatments are T1 to T7.
The `colour` column is kept for compatibility; presets carry their own tint.
The strobe column, `period:amp`, flashes: it is a 2-frame brightness pulse
made as an exposure animation in Metal (`--look-anim`, hold keyframes).
No ffmpeg filter does look work.
Shipped sequences: `looks/seq-reel1.txt`, `looks/seq-reel2.txt`,
`looks/seq-reel3.txt`, scaled to `model.mp4` at 9.13 s.
