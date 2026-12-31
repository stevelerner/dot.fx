# looks/ — reel recipes (v3: Metal only)

Every look effect is a Metal compute kernel run through `dotpipe --look`.
ffmpeg only decodes/encodes (and lays out previews); no ffmpeg filter does
look work. See `AGENTS.md` for the Metal-only rule.

- `table.sh` — render a sequence table (`seq-reel{1,2,3}.txt`) to one mp4:
  each segment goes ffmpeg (raw RGB24) → `dotpipe --look <T>` → ffmpeg
  (libx264 crf 18 yuv420p), concatenated losslessly. A `period:amp`
  strobe is applied as an `eq` filter on the finished segment (sequencing
  stays in shell). The `colour` column is kept for table compatibility;
  presets carry their own tint.
- The `strobe` column in the seq files is a 2-frame brightness pulse
  rendered as an animated exposure in Metal (`--look-anim`, hold
  keyframes; see `table.sh`).
- `seq-reel{1,2,3}.txt` — treatment sequences scaled to model.mp4's 9.13 s.

Presets (defined in `dotpipe/look_presets.c`): T1 green, T2 ice-white, T3 outline
(white), T4 blue grain, T5 dots-only (cyan), T6 dash field (green), T6dim,
T7 olive. Stages: curves, exposure, edges, ccball, tint, glow (pyramid),
qca, diffuse — all in `core/metal_fx.metal`.

---

# Golden baseline

## Shared stack (all non-T6 presets)

`curves -> exposure -> [edges] -> ccball -> tint -> glow x3 -> qca`

- curves: (0,0), (0.31,0.31), (0.69,0.84), (1,1); blue mid bump +0.06
- ccball (common): pitch 3.6, size 110, shading -50, displace 58,
  property brightness, scatter 0, Crisp
- glow: 20%/10/0.7, 40%/300/1.0, 60%/600/1.3 (radius scaled by W/1920)
- tint amount 1.0 throughout

## Per-treatment values (copied from `look_load_preset`, dotpipe/look_presets.c)

| preset | exposure (offset, gamma) | extra stage | tint black -> white | qca |
|---|---|---|---|---|
| T1 green | 0.5 (0, 1) | — | (0,15,0) -> (170,255,170) | 101.5 |
| T2 ice | 0.5 (0, 1) | — | (0,15,30) -> (168,240,255) | 101.5 |
| T3 outline | 0.5 (0, 1) | edges amount 0.4 before ccball | (0,15,30) -> (168,240,255) | 101.5 |
| T4 blue | 0.5 (0, 1) | — | (0,15,30) -> (140,200,255) | 100.8 |
| T5 dots-only | 0.5 (-0.1, 1) | — | (0,0,60) navy -> (140,220,255) | 100.3 |
| T7 olive | 0.5 (0, 1) | — | (25,30,10) -> (170,200,140) | 101.5 |

T6 (approved, diffuse OFF): curves -> exposure 0.5 -> ccball
(110, -50, displace 58 brightness, Crisp) -> tint green
(0,15,0) -> (170,255,170) -> glow 20%/10/0.7, 40%/300/1.0,
60%/600/1.3; no qca, no diffuse. Final: `model-looks-t6.mp4`.
T6dash (original dash field): exposure 0.5 -> ccball (110, -50,
displace 100 saturation, Medium) -> diffuse (error 0.7, green
palette) -> tint green -> glow 20%/50/0.7, 40%/300/0.7,
60%/600/0.4; no qca. Final: `model-looks-t6-dashfield.mp4`.
T6diffuse: T6 stack with diffuse (error 0.7, green palette) before
tint. Final: `model-looks-t6-diffuse.mp4`. T6dim is the dim tint
variant of T6dash.

## Render command

```sh
ffmpeg -nostdin -y -i inputvideos/model.mp4 -f rawvideo -pix_fmt rgb24 - \
  | ./dotpipe/dotpipe -w 720 -h 1280 --fps 30 --look <T1|T2|T3|T4|T5|T7> \
  | ffmpeg -nostdin -y -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 30 -i - \
      -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p outputvideos/model-looks-<name>.mp4
```

Reels: `sh run-scripts-dotpipe/model-reel{1,2,3}-looks.sh` (via
`looks/table.sh`).

T6 is the approved version, T6dash and T6diffuse are separate looks.

## Looks picked on 2026-12-31

| Look | Built from |
|---|---|
| `PFX-dots-small` | `PFX-halftone`, pitch 4 px, exposure gamma 1.5, `ccball.follow=1`, glow 2/3 intensity 0.5/0.6, pulse depth 0, `matte.level=0` |
| `PFX-dots-medium` | `PFX-halftone`, pitch 6 px, exposure gamma 1.5, `ccball.follow=1`, glow 2/3 intensity 0.5/0.6, pulse depth 0, `matte.level=0` |
| `PFX-dots-large` | `PFX-halftone`, pitch 8 px, exposure gamma 1.5, `ccball.follow=1`, glow 2/3 intensity 0.5/0.6, pulse depth 0, `matte.level=0` |
| `PFX-lines-fine` | `PFX-matrix-x`, pitch 2 px (rows 4 px apart), `matte.level=0` |
| `PFX-strings` | exposure 0.5, dashes (cell 3×3, dash_h 2, wave_amp 6), tint (0,10,0) → (90,255,60), glow ×3 (0.2/0.6/1.0), qca 100.3; flicker `wiggle(10,0.07,131)` |
| `PFX-strings-hot` | `PFX-strings`, tint white (130,255,90), glow ×3 (0.4/0.7/1.0) |
| `PFX-glow-strings` | `PFX-dots-small` exactly, plus a `behind` stage last; the background is `PFX-strings` |

`--look-glow <x>` (0..4, default 1) multiplies the intensity of every glow layer in the look; use `-g <x>` with `looks/render.sh`.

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

## PFX v4 presets (17, golden-locked)

Defined in `dotpipe/look_presets.c` (`look_load_preset`); all use the
curves -> exposure -> ccball -> tint -> glow x3 -> qca recipe unless
noted, with `--look-anim` bursts/wiggles. Locked in
`tests/golden.sh` (single piped frame + in-stream frame 90 each).

`PFX-transition, PFX-red, PFX-pink, PFX-chromatic, PFX-trippy,
PFX-bluehologram, PFX-bluehologram-glitch, PFX-bluedisplace,
PFX-classicdisplace, PFX-matrixglitch, PFX-corrupt, PFX-modulation,
PFX-chromaticmod, PFX-hyperdrive, PFX-matrixparticle, PFX-glitchycolor,
PFX-data`

Name only (first guesses, no panel-tile crop): `PFX-classicdisplace`,
`PFX-matrixglitch`, `PFX-corrupt`, `PFX-hyperdrive`,
`PFX-matrixparticle`, `PFX-glitchycolor`, `PFX-data`.
Finals: `outputvideos/model-pfx-<name>.mp4` (274 frames). The pictures are
`docs/screenshots/{full-,}model-pfx-NAME.jpg`, made by `tools/readme-thumbs.sh`.
