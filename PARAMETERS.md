# Effect parameters — details

The flags take raw values (0–1 strengths, px, frames); `--wow` runs on a 24 fps clock. The run scripts in
`run-scripts-dotpipe/` are the source of truth for approved levels.

Parameter order is positional, left to right, as listed below.

## `vid.shadowmask` — `--mask <type> <intensity> <pitch>`

- `type` — picks the subpixel mask pattern: `grille` (vertical aperture-grille stripes), `slot` (mask + slot) or `triad` (per-subpixel dots)
- `intensity` — how hard the stripes/dark areas crush the image
- `pitch` — stripe period in px

To set `type` = grille, `intensity` = 0.40, and `pitch` = 2, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --mask grille 0.40 2 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.scanlines` — `--scanlines <intensity> <period> <offset>`

- `intensity` — depth of the dark lines
- `period` — rows per line+gap
- `offset` — shifts the pattern vertically

To set `intensity` = 1.0, `period` = 2, and `offset` = 0, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --scanlines 1.0 2 0 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.chromablood` — `--bleed <radius> <amount>`

- `amount` — strength (0 = off)

To set `radius` = 14 and `amount` = 1.0, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --bleed 14 1.0 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.bloom` — `--bloom <amount> <threshold> <radius>`

- `amount` — glow strength (0 = off)
- `threshold` — how bright a pixel must be to bloom (0–1)
- `radius` — glow spread in px

To set `amount` = 2.5, `threshold` = 0.05, and `radius` = 28, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --bloom 2.5 0.05 28 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.barrel` — `--barrel <amount> <zoom>`

- `amount` — curvature strength (0 = off)
- `zoom` — magnifies slightly so the image still fills the curved margin (0 = off)

To set `amount` = 0.8 and `zoom` = 1.0, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --barrel 0.8 1.0 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.vignette` — `--vignette <amount>`

- `amount` — corner crush (0 = off)

To set `amount` = 1.0, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --vignette 1.0 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.overscan` — `--overscan <radius> <margin>`

- `radius` — corner roundness, px
- `margin` — how far the crop cuts in, px

To set `radius` = 140 and `margin` = 44, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --overscan 140 44 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.lumar` — `--lumar <amount> <wavelength>`

- `amount` — halo strength (0 = off)
- `wavelength` — spacing of the ring oscillation, px

To set `amount` = 1.5 and `wavelength` = 4, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --lumar 1.5 4 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.rainbow` — `--rainbow <amount> <period_y> <period_t>`

- `amount` — strength (0 = off)
- `period_y` — rows per phasing beat
- `period_t` — frames per beat

To set `amount` = 1.5, `period_y` = 48, and `period_t` = 8, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --rainbow 1.5 48 8 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `vid.tapewow` — `--wow <amplitude> <period>`

- `amplitude` — drift in px (0 = off)
- `period` — frames per full wobble

To set `amplitude` = 26 and `period` = 60, execute the following:

```sh
ffmpeg -i in.mov -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --wow 26 60 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - out.mp4
```

## `looks/` — ffmpeg reel recipes (stage-1 `-vf` chains)

`looks/table.sh <table> <input> <output>` renders a per-shot look
table (`start end treatment colour [strobe]`) through
`dotpipe --look` (Metal only; see `looks/README.md` for preset values)
and concatenates the segments. Treatments: T1 hologram, T2 LCD grid,
T3 outline, T4 blue grain, T5 dots-only, T6/T6dash/T6diffuse dash
field, T7 olive. Shipped sequences: `looks/seq-reel1.txt`,
`seq-reel2.txt`, `seq-reel3.txt`; render scripts:
`run-scripts-dotpipe/model-reel{1,2,3}-looks.sh`.
