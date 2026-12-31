# dot.fx

**Turn video into particles.** Holographic dot looks and retro CRT/VHS effects for macOS, piped through any `ffmpeg`.

Requires a Mac with Apple silicon (M1 or later). Everything runs on the GPU with Metal.

<table>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-input.jpg"><img src="docs/screenshots/model-final-input.jpg" width="150" height="150" alt="Original"></a><br><b>Original</b><br><sub>the source frame</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-lines-fine.jpg"><img src="docs/screenshots/model-lines-fine.jpg" width="150" height="150" alt="Fine lines"></a><br><b>Fine lines</b><br><sub>tight glowing rows</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-dots-small.jpg"><img src="docs/screenshots/model-dots-small.jpg" width="150" height="150" alt="Fine dots"></a><br><b>Fine dots</b><br><sub>small dots sized by light</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-strings-hot.jpg"><img src="docs/screenshots/model-strings-hot.jpg" width="150" height="150" alt="Shimmer"></a><br><b>Shimmer</b><br><sub>flickering strings</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-strings.jpg"><img src="docs/screenshots/model-strings.jpg" width="150" height="150" alt="Soft shimmer"></a><br><b>Soft shimmer</b><br><sub>the same strings, plain green</sub></td>
</tr>
<tr>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-glow-strings.jpg"><img src="docs/screenshots/model-glow-strings.jpg" width="150" height="150" alt="Glow strings"></a><br><b>Glow strings</b><br><sub>glowing dots on the person, dim strings behind</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-lines.jpg"><img src="docs/screenshots/model-final-lines.jpg" width="150" height="150" alt="Lines"></a><br><b>Lines</b><br><sub>rows of dots that bend along the form</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-dots.jpg"><img src="docs/screenshots/model-final-dots.jpg" width="150" height="150" alt="Dots"></a><br><b>Dots</b><br><sub>separate round dots with dark gaps</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-waves.jpg"><img src="docs/screenshots/model-final-waves.jpg" width="150" height="150" alt="Waves"></a><br><b>Waves</b><br><sub>rows that ripple with image depth</sub></td>
<td align="center" valign="top" width="20%"><a href="docs/screenshots/full-model-final-glitch.jpg"><img src="docs/screenshots/model-final-glitch.jpg" width="150" height="150" alt="Glitch"></a><br><b>Glitch</b><br><sub>bursts of tearing and displacement</sub></td>
</tr>
</table>

<p align="center">
<b>▶ Watch Fine lines:</b> <a href="outputvideos/final-fine-lines.mp4">normal speed</a> · <a href="outputvideos/final-slow-fine-lines.mp4">half speed</a> · <a href="inputvideos/model.mp4">original video</a><br>
<sub>Click any image for full size. Model: <a href="https://www.instagram.com/myahcoyle/">myah</a></sub>
</p>

The video itself drives every dot: brightness sets its size, colour and depth, so the subject becomes the particles instead of
sitting behind a filter.

## Quick start

```sh
xcode-select --install      # if you don't have the command-line tools
brew install ffmpeg-full
brew link --overwrite --force ffmpeg-full   # puts it on your PATH
git clone https://github.com/stevelerner/dot.fx && cd dot.fx
make
```

Render a particle look:

```sh
sh run-scripts-dotpipe/model-lines-fine.sh
sh run-scripts-dotpipe/model-lines-fine.sh -i my.mp4 -o out.mp4
```

The scripts take the size and frame rate from the video.

Or pipe it yourself:

```sh
ffmpeg -nostdin -v error -i inputvideos/model.mp4 -f rawvideo -pix_fmt rgb24 - | \
  ./dotpipe/dotpipe -w 720 -h 1280 --fps 30 --look PFX-lines-fine | \
  ffmpeg -nostdin -y -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 30 -i - -crf 18 -pix_fmt yuv420p out.mp4
```

For Lines, Dots, Waves and Glitch, add `--look-set matte.level=0` to keep the whole scene.

Double-size dots: `sh run-scripts-dotpipe/model-dots-2x.sh` (1440 px wide; the px settings only look right at that width).
Double-size fine lines: `sh run-scripts-dotpipe/model-lines-2x.sh` (1440 px wide; the px settings only look right at that width).

| Look | Preset |
|---|---|
| Fine lines | `PFX-lines-fine` |
| Fine dots, follow the head | `PFX-dots-small`, `PFX-dots-medium`, `PFX-dots-large` |
| Shimmer | `PFX-strings-hot`, `PFX-strings` |
| Glowing person, strings behind | `PFX-glow-strings` |
| Lines | `PFX-matrix-x` |
| Dots | `PFX-matrix-dots` |
| Waves | `PFX-modulation-waves` |
| Glitch | `PFX-glitch-x` |

- **Your own video:** set `-w`, `-h`, `--fps`, `-s` and `-r` to match it.
- **Isolate the person:** Lines, Dots, Waves and Glitch fade the background to near black unless you add `--look-set matte.level=0`.
  For the fine dots and lines, add `--look-set matte.level=0.08`.
- **Bright videos:** a white wall or daylight can wash a look out; for Shimmer, Soft shimmer and Fine lines use `--look-glow 0.25`, or `-g 0.25` with the ready-made scripts.
- **Animals and objects:** add `--subject any` (the default is `person`).
- **`PFX-glow-strings` settings** (set as `behind.…`): `gain` (brightness of the person), `level` (brightness of the background), `halo` (strength of the glow around the person), `halo_r` (glow radius, px at 720 wide), `inside` (how much of the glow also lies on the person). Example: `--look-set behind.halo=1.6 behind.level=0.4`
- **Half speed:** add `-vf "setpts=2*PTS,fps=30"` before `-f` in the first `ffmpeg`.

## More particle looks

Use any name below with `--look`. Preset values are in [`looks/README.md`](looks/README.md).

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

## Retro and engraving effects

<table>
<tr>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-vintage.jpg"><img src="docs/screenshots/model-vintage.jpg" width="150" height="150" alt="Vintage stack"></a><br><b>Vintage stack</b><br><sub>nine CRT and VHS effects, like a worn broadcast tape</sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-spacengrave.jpg"><img src="docs/screenshots/model-spacengrave.jpg" width="150" height="150" alt="Spacengrave"></a><br><b>Spacengrave</b><br><sub>only the subject, engraved in white lines on black</sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-swarm.jpg"><img src="docs/screenshots/model-swarm.jpg" width="150" height="150" alt="Swarm"></a><br><b>Swarm</b><br><sub>particles that travel with the subject</sub></td>
<td align="center" valign="top" width="25%"><a href="docs/screenshots/full-model-dotgate.jpg"><img src="docs/screenshots/model-dotgate.jpg" width="150" height="150" alt="Dotgate"></a><br><b>Dotgate</b><br><sub>a field of wobbling dots</sub></td>
</tr>
</table>

Stack effects by listing flags. They apply left to right:

```sh
ffmpeg -nostdin -v error -i inputvideos/model.mp4 -f rawvideo -pix_fmt rgb24 - | \
  ./dotpipe/dotpipe -w 720 -h 1280 --scanlines 0.65 3 0 --vignette 0.7 | \
  ffmpeg -nostdin -y -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 30 -i - -pix_fmt yuv420p out.mp4
```

<details>
<summary><b>All 16 effects</b></summary>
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
| `--glitch` | slice tears, block tiles, RGB split, static and v-sync tears, in bursts |

**Dots, engraving and trails**

| Flag | What it does |
|---|---|
| `--dotgate` | the subject becomes a field of slowly wobbling dots on black |
| `--dotportal` | separated, floating dots sized by tone and bent by the form. Options: dashes, rings or crosses, blue-noise stipple, a second depth layer |
| `--spacengrave` | the subject as an engraved line screen, like the president on a dollar bill. Options: contour lines, density by shadow |
| `--vapor` | slow-motion trail and haze over the whole stream; goes last |
| `--swarm` | persistent particles born on the subject that travel with it and fade out |

Every flag's values and ranges: [`PARAMETERS.md`](PARAMETERS.md).

</details>

<details>
<summary><b>Ready-made render scripts</b></summary>
<br>

All are in `run-scripts-dotpipe/`, take `[-i input] [-o output]`, and write to `outputvideos/`.

| Script | Look |
|---|---|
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
| `model-gamma-spacengrave-invert-metal.sh` | spacengrave on an inverted video |
| `model-gamma-spacengrave-vapor-metal.sh` | spacengrave with a vapor trail, half speed |
| `model-gamma-dotportal-metal.sh` | dot.portal |
| `model-gamma-dotportal-invert-metal.sh` | dot.portal on an inverted video |
| `model-compare-3pane-metal.sh` | three-pane comparison: original, vintage, spacengrave |
| `model-vintage-metal.sh` | vintage CRT/VHS stack |
| `model-gamma-spacengrave-metal.sh` | spacengrave |
| `model-gamma-spacengrave-contour-metal.sh` | spacengrave with contour lines and density |
| `model-gamma-dotportal-dash-metal.sh` | portal dashes along the contour |
| `model-gamma-dotportal-stipple-metal.sh` | portal blue-noise stipple |
| `model-gamma-dotportal-depth-metal.sh` | portal depth layers |
| `model-gamma-swarm-metal.sh` | persistent particles on black |
| `model-reel1-looks.sh`, `model-reel2-looks.sh`, `model-reel3-looks.sh` | sequences of the T looks |

</details>

## How it is built

- `dotpipe/dotpipe.c` — command line and frame loop
- `dotpipe/look_presets.c` — the looks
- `core/*.metal` — the effects
- `core/look_params.h` — stage and setting names
- `tests/golden.sh` — checks that saved looks have not changed

## Learn more

- [`videoprocessdetails.md`](videoprocessdetails.md): how the effects work
- [`PARAMETERS.md`](PARAMETERS.md): every effect flag
- [`looks/README.md`](looks/README.md): particle presets
- [`PERFORMANCE.md`](PERFORMANCE.md): Metal timings against the reference build
