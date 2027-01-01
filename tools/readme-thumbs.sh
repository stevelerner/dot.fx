#!/bin/bash
# tools/readme-thumbs.sh — remake every README screenshot from frame 90
# (0-based) of inputvideos/model.mp4, starting from frame 0 every time.
# Each render goes straight from dotpipe's raw output to a temporary PNG,
# then both JPEGs are made from that PNG with magick. Same crop for all.
#   sh tools/readme-thumbs.sh
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 1
. "$ROOT/tests/lib.sh"
build || exit 1
T=$(mktemp -d /tmp/readme-thumbs.XXXXXX); trap 'rm -rf "$T"' EXIT
export T FFMPEG ROOT

render_one() {
    local name=$1 vf=$2 flags=$3 rc
    local stage1=("$FFMPEG" -hide_banner -loglevel error -nostdin -y \
        -i "$ROOT/inputvideos/model.mp4" -frames:v 91)
    [ -n "$vf" ] && stage1+=(-vf "$vf")
    stage1+=(-f rawvideo -pix_fmt rgb24 -)
    if [ -z "$flags" ]; then
        "${stage1[@]}" 2>"$T/$name.err" \
            | "$FFMPEG" -hide_banner -loglevel error -nostdin -y \
                -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - \
                -vf "select='eq(n,90)'" -frames:v 1 "$T/$name.png" 2>>"$T/$name.err"
    else
        # shellcheck disable=SC2086
        "${stage1[@]}" 2>"$T/$name.err" \
            | "$ROOT/dotpipe/dotpipe" -w 720 -h 1280 --fps 30 $flags 2>>"$T/$name.err" \
            | "$FFMPEG" -hide_banner -loglevel error -nostdin -y \
                -f rawvideo -pix_fmt rgb24 -s 720x1280 -i - \
                -vf "select='eq(n,90)'" -frames:v 1 "$T/$name.png" 2>>"$T/$name.err"
    fi
    local ps=("${PIPESTATUS[@]}") rc=0 i
    for i in "${ps[@]}"; do [ "$i" -eq 0 ] || rc=1; done
    [ "$rc" -eq 0 ] && [ -s "$T/$name.png" ] || { echo "FAIL: render $name"; return 1; }
    magick "$T/$name.png" -quality 92 -sampling-factor 4:4:4 \
        "$ROOT/docs/screenshots/full-model-$name.jpg" || { echo "FAIL: full $name"; return 1; }
    magick "$T/$name.png" -crop 720x720+0+150 +repage -resize 400x400 \
        -quality 88 -sampling-factor 4:4:4 \
        "$ROOT/docs/screenshots/model-$name.jpg" || { echo "FAIL: thumb $name"; return 1; }
    [ -s "$ROOT/docs/screenshots/full-model-$name.jpg" ] \
        && [ -s "$ROOT/docs/screenshots/model-$name.jpg" ] \
        || { echo "FAIL: output $name"; return 1; }
    echo "OK: $name"
}
export -f render_one

parse_line() {
    local name vf flags
    IFS='|' read -r name vf flags <<< "$1"
    render_one "$name" "$vf" "$flags"
}
export -f parse_line

# name|ffmpeg -vf before dotpipe|dotpipe flags
# Run in batches of at most 6 in parallel (xargs would split the flags on spaces).
specs=()
while IFS= read -r line; do specs+=("$line"); done <<'EOF'
final-input||
final-lines||--look PFX-matrix-x --look-set matte.level=0
final-dots||--look PFX-matrix-dots --look-set matte.level=0
final-waves||--look PFX-modulation-waves --look-set matte.level=0
final-glitch||--look PFX-glitch-x --look-set matte.level=0
looks-t1||--look T1
looks-t2||--look T2
looks-t3||--look T3
looks-t4||--look T4
looks-t5||--look T5
looks-t6||--look T6
looks-t6dash||--look T6dash
looks-t6diffuse||--look T6diffuse
looks-t7||--look T7
vintage||--bloom 1.20 0.10 16 --bleed 4 1.0 --lumar 0.50 4 --rainbow 0.80 48 16 --wow 8 90 --scanlines 0.65 3 0 --mask grille 0.048 3 --vignette 0.70 --barrel 0.41 1.0 --overscan 24 4
glow-strings||--look PFX-glow-strings
dots-small||--look PFX-dots-small
lines-fine||--look PFX-lines-fine
strings||--look PFX-strings
strings-hot||--look PFX-strings-hot
trails-dots||--look PFX-dots-small --look-set matte.level=0 --look-trails 1
trails-lines||--look PFX-lines-fine --look-trails 1
trails-shimmer||--look PFX-strings-hot --look-trails 1
trails-glow||--look PFX-glow-strings --look-trails 1
color-grey||--look PFX-glow-strings --look-trails 1 --look-color grey
color-red||--look PFX-glow-strings --look-trails 1 --look-color red
color-amber||--look PFX-glow-strings --look-trails 1 --look-color amber
color-green||--look PFX-glow-strings --look-trails 1 --look-color green
color-cyan||--look PFX-glow-strings --look-trails 1 --look-color cyan
color-blue||--look PFX-glow-strings --look-trails 1 --look-color blue
color-purple||--look PFX-glow-strings --look-trails 1 --look-color purple
color-pink||--look PFX-glow-strings --look-trails 1 --look-color pink
pfx-transition||--look PFX-transition
pfx-red||--look PFX-red
pfx-pink||--look PFX-pink
pfx-chromatic||--look PFX-chromatic
pfx-trippy||--look PFX-trippy
pfx-bluehologram||--look PFX-bluehologram
pfx-bluehologram-glitch||--look PFX-bluehologram-glitch
pfx-bluedisplace||--look PFX-bluedisplace
pfx-classicdisplace||--look PFX-classicdisplace
pfx-matrixglitch||--look PFX-matrixglitch
pfx-corrupt||--look PFX-corrupt
pfx-modulation||--look PFX-modulation
pfx-chromaticmod||--look PFX-chromaticmod
pfx-hyperdrive||--look PFX-hyperdrive
pfx-matrixparticle||--look PFX-matrixparticle
pfx-glitchycolor||--look PFX-glitchycolor
pfx-data||--look PFX-data
EOF
fail=0
i=0
while [ "$i" -lt "${#specs[@]}" ]; do
    pids=()
    for j in 1 2 3 4 5 6; do
        [ "$i" -lt "${#specs[@]}" ] || break
        parse_line "${specs[$i]}" &
        pids+=($!)
        i=$((i + 1))
    done
    for pid in "${pids[@]}"; do
        wait "$pid" || fail=1
    done
done
# Re-verify every output in the specs list above.
for spec in "${specs[@]}"; do
    name=${spec%%|*}
    [ -s "docs/screenshots/model-$name.jpg" ] \
        && [ -s "docs/screenshots/full-model-$name.jpg" ] || { echo "FAIL: missing $name"; fail=1; }
done
exit $fail
