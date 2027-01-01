# Options

```sh
ffmpeg -i in.mp4 -f rawvideo -pix_fmt rgb24 - |
  ./dotpipe/dotpipe -w 720 -h 1280 --fps 30 --scanlines 0.65 3 0 |
  ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 30 -i - -pix_fmt yuv420p out.mp4
```

ffmpeg decodes and encodes. dotpipe reads raw RGB24 and writes raw RGB24.

## General

| Option | Values | Default |
|---|---|---|
| `-w` | width in px, 1-16384 | required |
| `-h` | height in px, 1-16384 | required |
| `--fps` | a number, or a fraction like `30000/1001`, 1-1000 | 24 |

## Vintage effects

Effects run in the order given. Each can be given once. Strength 0 is off.
`--wow` period counts on a 24 per second clock.

Tip: put `--wow` before `--scanlines`, `--mask`, `--vignette`, `--barrel` and
`--overscan`, so the picture drifts inside the glass.

| Flag | Values | Left out |
|---|---|---|
| `--scanlines` | `<intensity 0-1> <period> <offset>`: intensity is the depth of the dark lines; period is rows per line and gap; offset shifts the pattern vertically | none |
| `--mask` | `<grille\|slot\|triad> <intensity 0-1> <pitch>`: grille is vertical stripes, slot is a mask and slot, triad is per-subpixel dots; intensity crushes the dark areas; pitch is the stripe period in px | none |
| `--barrel` | `<amount 0-1> [zoom 0-1]`: amount is the curvature; zoom magnifies so the picture still fills the curved margin | `zoom` defaults to 0 |
| `--bloom` | `<amount 0-2> [threshold 0-1] [radius]`: amount is the glow strength; threshold is how bright a pixel must be to bloom; radius is the glow spread in px | `threshold` defaults to 0.10, `radius` to 16 |
| `--vignette` | `<amount 0-1>`: corner darkening | none |
| `--overscan` | `<radius> [margin]`: radius is the corner roundness in px; margin is how far the crop cuts in, in px | `margin` defaults to 8 |
| `--bleed` | `<radius> [amount 0-1]`: radius is the fringe radius in px; amount is the strength | `amount` defaults to 1.0 |
| `--lumar` | `<amount 0-2> <wavelength>`: amount is the halo strength; wavelength is the spacing of the ring oscillation in px | none |
| `--rainbow` | `<amount 0-2> <period_y> <period_t>`: amount is the strength; `period_y` is rows per beat; `period_t` is frames per beat | none |
| `--wow` | `<amplitude> [period]`: amplitude is the drift in px; period is frames per full wobble, on a 24 per second clock | `period` defaults to 90 |

## Looks

Only one of `--look` and `--look-stack` can be given. `--look-set`,
`--look-anim`, `--look-glow`, `--look-auto`, `--look-trails`, `--look-color` and `--subject` need one of them.
All setting names are in the table at the top of `dotpipe/dotpipe.c`.

| Option | Values |
|---|---|
| `--look` | `<preset>` |
| `--look-stack` | `<stage,stage,...>`: stages in order |
| `--look-set` | `stage.key=value`, one or more; use `stage#2.key` for the second stage of the same name |
| `--look-anim` | `stage.key=spec`, one or more. A spec is keyframes `frame:value[:linear\|easeInOut\|hold]`, or `wiggle(freq,amount,seed)`, or `posterize(fps,wiggle(...))` |
| `--look-glow` | `<0-4>`: multiplier for all glow intensities. Default 1 |
| `--look-auto` | `on` or `off`: level bright video before the look; dark video is left alone. Default `on` with `--look`, `off` with `--look-stack` |
| `--look-trails` | `<0-1>`: moving dots leave a fading trail; the strength. Default 0, off. `--look-set trail.fade=` sets how many seconds it lasts (0.05-10, default 1) |
| `--look-color` | name or `<0-360>`: `grey` (same as `gray`, `bw`), `red`, `amber`, `green`, `cyan`, `blue`, `purple`, `pink`, or degrees on the colour wheel. Default: the look's own colour. `--look-set color.sat=` makes it paler (0-1, default 1) |
| `--subject` | `person` or `any`. Default `person` |

Wrong values are refused with a message.
