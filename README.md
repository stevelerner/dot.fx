# dot.fx

**Turn video into particles.** Particle looks and a vintage CRT/VHS stack for macOS, piped through any `ffmpeg`.

Requires a Mac with Apple silicon (M1 or later). Everything runs on the GPU with Metal.

<table>
<tr>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-trails-dots.jpg"><img src="docs/screenshots/model-trails-dots.jpg" width="200" height="200" alt="Fine dots"></a><br><b>Fine dots</b><br><sub>small dots sized by light</sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-trails-lines.jpg"><img src="docs/screenshots/model-trails-lines.jpg" width="200" height="200" alt="Fine lines"></a><br><b>Fine lines</b><br><sub>tight glowing rows</sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-trails-shimmer.jpg"><img src="docs/screenshots/model-trails-shimmer.jpg" width="200" height="200" alt="Shimmer"></a><br><b>Shimmer</b><br><sub>flickering strings</sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-trails-glow.jpg"><img src="docs/screenshots/model-trails-glow.jpg" width="200" height="200" alt="Glowing person"></a><br><b>Glowing person</b><br><sub>glowing dots in front, strings behind</sub></td>
</tr>
</table>

All four are shown with light trails: whatever moves leaves glowing dots behind that fade out.

The video itself drives every dot: brightness sets its size, colour and depth, so the subject becomes the particles instead of
sitting behind a filter.

## Watch

All four looks in one video. Click a picture to play it.

<table>
<tr>
<td align="center" valign="top" width="50%"><a href="outputvideos/four-looks-model.mp4"><img src="docs/screenshots/four-looks-model.jpg" width="400" alt="Model"></a><br><b>Model</b></td>
<td align="center" valign="top" width="50%"><a href="outputvideos/four-looks-car.mp4"><img src="docs/screenshots/four-looks-car.jpg" width="400" alt="Car"></a><br><b>Car</b></td>
</tr>
<tr>
<td align="center" valign="top" width="50%"><a href="outputvideos/four-looks-dog.mp4"><img src="docs/screenshots/four-looks-dog.jpg" width="400" alt="Dog"></a><br><b>Dog</b></td>
<td align="center" valign="top" width="50%"><a href="outputvideos/four-looks-two-people.mp4"><img src="docs/screenshots/four-looks-two-people.jpg" width="400" alt="Two people"></a><br><b>Two people</b></td>
</tr>
</table>

<p><sub>Original: <a href="inputvideos/model.mp4">model video</a>. Model: <a href="https://www.instagram.com/myahcoyle/">myah</a></sub></p>

## Quick start

```sh
xcode-select --install      # if you don't have the command-line tools
brew install ffmpeg-full
brew link --overwrite --force ffmpeg-full   # puts it on your PATH
git clone https://github.com/stevelerner/dot.fx && cd dot.fx
make
```

Render your video in all four looks:

```sh
sh run-scripts-dotpipe/four-looks.sh
sh run-scripts-dotpipe/four-looks.sh -i my.mp4 -o out.mp4
```

Or one look with trails:

```sh
sh run-scripts-dotpipe/model-dots-small.sh -t 1 -i my.mp4 -o out.mp4
```

The other three are `model-lines-fine.sh`, `model-strings-hot.sh` and `model-glow-strings.sh`. The scripts take the size and frame rate from the video.

Or pipe it yourself:

```sh
ffmpeg -nostdin -v error -i inputvideos/model.mp4 -f rawvideo -pix_fmt rgb24 - | \
  ./dotpipe/dotpipe -w 720 -h 1280 --fps 30 --look PFX-lines-fine --look-trails 1 | \
  ffmpeg -nostdin -y -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 30 -i - -crf 18 -pix_fmt yuv420p out.mp4
```

## Colours

Every look comes in any colour. Add `-c` to a script or `--look-color` to dotpipe.

<table>
<tr>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-grey.jpg"><img src="docs/screenshots/model-color-grey.jpg" width="200" height="200" alt="Black and white"></a><br><b>Black and white</b><br><sub><code>-c grey</code></sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-red.jpg"><img src="docs/screenshots/model-color-red.jpg" width="200" height="200" alt="Red"></a><br><b>Red</b><br><sub><code>-c red</code></sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-amber.jpg"><img src="docs/screenshots/model-color-amber.jpg" width="200" height="200" alt="Amber"></a><br><b>Amber</b><br><sub><code>-c amber</code></sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-green.jpg"><img src="docs/screenshots/model-color-green.jpg" width="200" height="200" alt="Green"></a><br><b>Green</b><br><sub><code>-c green</code></sub></td>
</tr>
<tr>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-cyan.jpg"><img src="docs/screenshots/model-color-cyan.jpg" width="200" height="200" alt="Cyan"></a><br><b>Cyan</b><br><sub><code>-c cyan</code></sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-blue.jpg"><img src="docs/screenshots/model-color-blue.jpg" width="200" height="200" alt="Blue"></a><br><b>Blue</b><br><sub><code>-c blue</code></sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-purple.jpg"><img src="docs/screenshots/model-color-purple.jpg" width="200" height="200" alt="Purple"></a><br><b>Purple</b><br><sub><code>-c purple</code></sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-color-pink.jpg"><img src="docs/screenshots/model-color-pink.jpg" width="200" height="200" alt="Pink"></a><br><b>Pink</b><br><sub><code>-c pink</code></sub></td>
</tr>
</table>

### Black and white (greyscale)

```sh
sh run-scripts-dotpipe/four-looks.sh -c grey -i my.mp4 -o grey.mp4
sh run-scripts-dotpipe/model-dots-small.sh -t 1 -c grey -i my.mp4 -o grey.mp4
```

`grey`, `gray` and `bw` are the same.

### All the colours

```sh
sh run-scripts-dotpipe/four-looks.sh -c red -i my.mp4 -o red.mp4
sh run-scripts-dotpipe/four-looks.sh -c amber -i my.mp4 -o amber.mp4
sh run-scripts-dotpipe/four-looks.sh -c green -i my.mp4 -o green.mp4
sh run-scripts-dotpipe/four-looks.sh -c cyan -i my.mp4 -o cyan.mp4
sh run-scripts-dotpipe/four-looks.sh -c blue -i my.mp4 -o blue.mp4
sh run-scripts-dotpipe/four-looks.sh -c purple -i my.mp4 -o purple.mp4
sh run-scripts-dotpipe/four-looks.sh -c pink -i my.mp4 -o pink.mp4
```

For one look, use the same `-c` with its script, for example:

```sh
sh run-scripts-dotpipe/model-lines-fine.sh -t 1 -c blue -i my.mp4 -o blue.mp4
```

### Any other colour

A number from 0 to 360 is a place on the colour wheel: 0 red, 60 yellow, 120 green, 180 cyan, 240 blue, 300 magenta.

```sh
sh run-scripts-dotpipe/model-lines-fine.sh -t 1 -c 60 -i my.mp4 -o yellow.mp4
```

For a paler colour add `-s color.sat=0.5`.

If you pipe it yourself, add `--look-color blue` after `--look`.

## Looks and settings

| Look | Preset |
|---|---|
| Fine dots, follow the head | `PFX-dots-small`, `PFX-dots-medium`, `PFX-dots-large` |
| Fine lines | `PFX-lines-fine` |
| Shimmer | `PFX-strings-hot` |
| Glowing person, strings behind | `PFX-glow-strings` |
| Soft shimmer | `PFX-strings` |
| Lines | `PFX-matrix-x` |
| Dots | `PFX-matrix-dots` |
| Waves | `PFX-modulation-waves` |
| Glitch | `PFX-glitch-x` |

- **Your own video:** set `-w`, `-h`, `--fps`, `-s` and `-r` to match it.
- **Isolate the person:** Lines, Dots, Waves and Glitch fade the background to near black unless you add `--look-set matte.level=0`.
  For the fine dots and lines, add `--look-set matte.level=0.08`.
- **Bright videos:** they are levelled automatically, so a white wall or daylight does not wash the look out. Turn it off with `--look-auto off`, or `-n` with the ready-made scripts. If the glow is still too strong for Shimmer, Soft shimmer or Fine lines, use `--look-glow 0.25`, or `-g 0.25`.
- **Light trails:** add `--look-trails 1`, or `-t 1` with the ready-made scripts: whatever moves leaves glowing dots behind that fade out. For longer trails add `--look-set trail.fade=2` (seconds, default 1).
- **Animals and objects:** add `--subject any` (the default is `person`). The ready-made particle scripts take `-a`.
- **`PFX-glow-strings` settings** (set as `behind.…`): `gain` (brightness of the person), `level` (brightness of the background), `halo` (strength of the glow around the person), `halo_r` (glow radius, px at 720 wide), `inside` (how much of the glow also lies on the person). Example: `--look-set behind.halo=1.6 behind.level=0.4`
- **Half speed:** add `-vf "setpts=2*PTS,fps=30"` before `-f` in the first `ffmpeg`.

For Lines, Dots, Waves and Glitch, add `--look-set matte.level=0` to keep the whole scene.

Double-size dots: `sh run-scripts-dotpipe/model-dots-2x.sh` (1440 px wide; the px settings only look right at that width).
Double-size fine lines: `sh run-scripts-dotpipe/model-lines-2x.sh` (1440 px wide; the px settings only look right at that width).

## More particle looks

Use any name below with `--look`. Preset values are in [`looks/README.md`](looks/README.md).

<details>
<summary><b>Soft shimmer, Lines, Dots, Waves, Glitch and the T looks</b></summary>
<br>

<table>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-strings.jpg"><img src="docs/screenshots/model-strings.jpg" width="150" height="150" alt="Soft shimmer"></a><br><b>Soft shimmer</b><br><sub>the same strings, plain green</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-lines.jpg"><img src="docs/screenshots/model-final-lines.jpg" width="150" height="150" alt="Lines"></a><br><b>Lines</b><br><sub>rows of dots that bend along the form</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-dots.jpg"><img src="docs/screenshots/model-final-dots.jpg" width="150" height="150" alt="Dots"></a><br><b>Dots</b><br><sub>separate round dots with dark gaps</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-waves.jpg"><img src="docs/screenshots/model-final-waves.jpg" width="150" height="150" alt="Waves"></a><br><b>Waves</b><br><sub>rows that ripple with image depth</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-glitch.jpg"><img src="docs/screenshots/model-final-glitch.jpg" width="150" height="150" alt="Glitch"></a><br><b>Glitch</b><br><sub>bursts of tearing and displacement</sub></td>
</tr>
</table>

<table>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t1.jpg"><img src="docs/screenshots/model-looks-t1.jpg" width="150" height="150" alt="T1"></a><br><code>T1</code><br><sub>green hologram</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t2.jpg"><img src="docs/screenshots/model-looks-t2.jpg" width="150" height="150" alt="T2"></a><br><code>T2</code><br><sub>ice-white LCD grid</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t3.jpg"><img src="docs/screenshots/model-looks-t3.jpg" width="150" height="150" alt="T3"></a><br><code>T3</code><br><sub>edge outline</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t4.jpg"><img src="docs/screenshots/model-looks-t4.jpg" width="150" height="150" alt="T4"></a><br><code>T4</code><br><sub>blue grain</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t5.jpg"><img src="docs/screenshots/model-looks-t5.jpg" width="150" height="150" alt="T5"></a><br><code>T5</code><br><sub>cyan dots only</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t6.jpg"><img src="docs/screenshots/model-looks-t6.jpg" width="150" height="150" alt="T6"></a><br><code>T6</code><br><sub>green lattice</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t6dash.jpg"><img src="docs/screenshots/model-looks-t6dash.jpg" width="150" height="150" alt="T6dash"></a><br><code>T6dash</code><br><sub>dash field</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t6diffuse.jpg"><img src="docs/screenshots/model-looks-t6diffuse.jpg" width="150" height="150" alt="T6diffuse"></a><br><code>T6diffuse</code><br><sub>T6 with dither</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-looks-t7.jpg"><img src="docs/screenshots/model-looks-t7.jpg" width="150" height="150" alt="T7"></a><br><code>T7</code><br><sub>muted olive</sub></td>
</tr>
</table>

Fine lines without trails: <a href="outputvideos/final-fine-lines.mp4">normal speed</a> · <a href="outputvideos/final-slow-fine-lines.mp4">half speed</a>

</details>

<details>
<summary><b>17 more hologram, glitch and modulation presets</b></summary>
<br>

<table>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-bluehologram.jpg"><img src="docs/screenshots/model-pfx-bluehologram.jpg" width="150" height="150" alt="PFX-bluehologram"></a><br><code>PFX-bluehologram</code><br><sub>ice-white and blue, slow drift</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-bluehologram-glitch.jpg"><img src="docs/screenshots/model-pfx-bluehologram-glitch.jpg" width="150" height="150" alt="PFX-bluehologram-glitch"></a><br><code>PFX-bluehologram-glitch</code><br><sub>blue hologram with bursts</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-bluedisplace.jpg"><img src="docs/screenshots/model-pfx-bluedisplace.jpg" width="150" height="150" alt="PFX-bluedisplace"></a><br><code>PFX-bluedisplace</code><br><sub>cyan, mild displacement</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-modulation.jpg"><img src="docs/screenshots/model-pfx-modulation.jpg" width="150" height="150" alt="PFX-modulation"></a><br><code>PFX-modulation</code><br><sub>cyan brightness bands</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-chromatic.jpg"><img src="docs/screenshots/model-pfx-chromatic.jpg" width="150" height="150" alt="PFX-chromatic"></a><br><code>PFX-chromatic</code><br><sub>blue with strong colour fringes</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-chromaticmod.jpg"><img src="docs/screenshots/model-pfx-chromaticmod.jpg" width="150" height="150" alt="PFX-chromaticmod"></a><br><code>PFX-chromaticmod</code><br><sub>bands, fringes, hue drift</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-red.jpg"><img src="docs/screenshots/model-pfx-red.jpg" width="150" height="150" alt="PFX-red"></a><br><code>PFX-red</code><br><sub>red tint and glow</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-pink.jpg"><img src="docs/screenshots/model-pfx-pink.jpg" width="150" height="150" alt="PFX-pink"></a><br><code>PFX-pink</code><br><sub>magenta tint and glow</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-trippy.jpg"><img src="docs/screenshots/model-pfx-trippy.jpg" width="150" height="150" alt="PFX-trippy"></a><br><code>PFX-trippy</code><br><sub>cycles through every hue</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-hyperdrive.jpg"><img src="docs/screenshots/model-pfx-hyperdrive.jpg" width="150" height="150" alt="PFX-hyperdrive"></a><br><code>PFX-hyperdrive</code><br><sub>fast cyan bands</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-matrixglitch.jpg"><img src="docs/screenshots/model-pfx-matrixglitch.jpg" width="150" height="150" alt="PFX-matrixglitch"></a><br><code>PFX-matrixglitch</code><br><sub>green with bursts</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-matrixparticle.jpg"><img src="docs/screenshots/model-pfx-matrixparticle.jpg" width="150" height="150" alt="PFX-matrixparticle"></a><br><code>PFX-matrixparticle</code><br><sub>green bands</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-classicdisplace.jpg"><img src="docs/screenshots/model-pfx-classicdisplace.jpg" width="150" height="150" alt="PFX-classicdisplace"></a><br><code>PFX-classicdisplace</code><br><sub>white, mild displacement</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-corrupt.jpg"><img src="docs/screenshots/model-pfx-corrupt.jpg" width="150" height="150" alt="PFX-corrupt"></a><br><code>PFX-corrupt</code><br><sub>blue bands with scatter</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-glitchycolor.jpg"><img src="docs/screenshots/model-pfx-glitchycolor.jpg" width="150" height="150" alt="PFX-glitchycolor"></a><br><code>PFX-glitchycolor</code><br><sub>hue-shifting bands</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-data.jpg"><img src="docs/screenshots/model-pfx-data.jpg" width="150" height="150" alt="PFX-data"></a><br><code>PFX-data</code><br><sub>fast blue bands</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-pfx-transition.jpg"><img src="docs/screenshots/model-pfx-transition.jpg" width="150" height="150" alt="PFX-transition"></a><br><code>PFX-transition</code><br><sub>20-frame transition burst</sub></td>
</tr>
</table>

</details>

## Vintage stack

<table>
<tr>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-vintage.jpg"><img src="docs/screenshots/model-vintage.jpg" width="150" height="150" alt="Vintage stack"></a><br><b>Vintage stack</b><br><sub>ten CRT and VHS effects, like a worn broadcast tape</sub></td>
</tr>
</table>

Render it: `sh run-scripts-dotpipe/model-vintage-metal.sh -i my.mp4 -o out.mp4`

Stack effects by listing flags. They apply left to right:

```sh
ffmpeg -nostdin -v error -i inputvideos/model.mp4 -f rawvideo -pix_fmt rgb24 - | \
  ./dotpipe/dotpipe -w 720 -h 1280 --fps 30 --scanlines 0.65 3 0 --vignette 0.7 | \
  ffmpeg -nostdin -y -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 30 -i - -pix_fmt yuv420p out.mp4
```

<details>
<summary><b>The 10 effects in the stack</b></summary>
<br>

**CRT and VHS**

| Flag | What it does |
|---|---|
| `--mask` | fine vertical stripes, slots or dot triads, like a real TV screen |
| `--scanlines` | darkens every other line |
| `--bleed` | red and blue colour bleed on vertical edges |
| `--bloom` | soft glow around the bright parts |
| `--barrel` | bends the picture outward like convex glass |
| `--vignette` | darkens the corners |
| `--overscan` | clips the border and corners, like a TV bezel |
| `--lumar` | a ringing halo around hard edges |
| `--rainbow` | a crawling colour fringe on the edges |
| `--wow` | the picture drifts slowly up and down, like worn tape |

Every flag's values and ranges: [`PARAMETERS.md`](PARAMETERS.md).

</details>

<details>
<summary><b>Ready-made render scripts</b></summary>
<br>

All are in `run-scripts-dotpipe/`, take `[-i input] [-o output]`, and write to `outputvideos/`.

| Script | Look |
|---|---|
| `four-looks.sh` | the four main looks with light trails in one video |
| `model-lines-fine.sh` | **Fine lines** (`PFX-lines-fine`) |
| `model-lines-2x.sh` | double-size fine lines (`PFX-lines-fine`, 1440 px wide) |
| `model-dots-small.sh` | **Fine dots**, small (`PFX-dots-small`) |
| `model-dots-medium.sh` | medium dots (`PFX-dots-medium`) |
| `model-dots-large.sh` | large dots (`PFX-dots-large`) |
| `model-dots-2x.sh` | double-size small dots (`PFX-dots-small`, 1440 px wide) |
| `model-strings-hot.sh` | **Shimmer** (`PFX-strings-hot`) |
| `model-strings.sh` | **Soft shimmer** (`PFX-strings`) |
| `model-glow-strings.sh` | glowing dots on the person, dim strings behind (`PFX-glow-strings`) |
| `model-lines.sh` | **Lines** |
| `model-dots.sh` | **Dots** |
| `model-waves.sh` | **Waves** |
| `model-glitch.sh` | **Glitch** |
| `model-vintage-metal.sh` | vintage CRT/VHS stack |
| `model-reel1-looks.sh`, `model-reel2-looks.sh`, `model-reel3-looks.sh` | sequences of the T looks |

</details>

## How it is built

- `dotpipe/dotpipe.c` — command line and frame loop
- `dotpipe/look_presets.c` — the looks
- `core/*.metal` — the effects
- `core/look_params.h` — stage and setting names
- `tests/golden.sh` — checks that saved looks have not changed

On an M4 Pro the ten vintage effects run at about 90 frames a second at 720x1280.

## Learn more

- [`PARAMETERS.md`](PARAMETERS.md): every effect flag
- [`looks/README.md`](looks/README.md): particle presets
