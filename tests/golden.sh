#!/bin/bash
# tests/golden.sh: byte-identity gate for the approved looks.
# Checks every line in tests/golden.sha256: each recipe (first 4 s of
# model.mp4, Metal) and each approved --look preset (one fixed frame at
# 1.5 s, or frame 90 from the 3.0333 s stream, Metal only) is rendered
# twice and both hashes must match the stored hash.
#
#   tests/golden.sh            check, in parallel (8 jobs, as golden-par.sh)
#   tests/golden.sh --update   rewrite tests/golden.sha256 from the current tree
#
# --update stays serial: it rewrites the hash file, so its renders must
# not run concurrently. The check path is parallel and read-only.
set -u
. "$(dirname "$0")/lib.sh"

if [ "${1:-}" = "--update" ]; then
    build || exit 1
    fail=0
    tmp=$(mktemp); tmpdir=$(mktemp -d); trap 'rm -f "$tmp"; rm -rf "$tmpdir"' EXIT
    for n in $(awk -F'|' '!/^#/ && NF==3 { k=$1; gsub(/ /,"",k); print k }' "$ROOT/tests/recipes.txt"); do
        # shellcheck disable=SC2046
        got=$(run_hash "$(recipe_filter "$n")" $(recipe_flags "$n"))
        echo "$n $got" >> "$tmp"
    done
    # Approved --look presets: one fixed frame, Metal only (no CPU fallback).
    "$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
        -frames:v 1 -f rawvideo -pix_fmt rgb24 "$tmpdir/frame.raw" || exit 1
    "$FFMPEG" -hide_banner -loglevel error -nostdin -y -t 3.0333 -i "$INPUT" \
        -f rawvideo -pix_fmt rgb24 "$tmpdir/stream90.raw" || exit 1
    for p in T1 T2 T3 T4 T5 T7 T6 T6dash T6diffuse; do
        h1=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/frame.raw" 2>/dev/null \
            | shasum -a 256 | cut -d' ' -f1)
        echo "look-$p $h1" >> "$tmp"
    done
    # Adopted PFX-* candidates: hash the single piped frame (frame 0 of
    # the effect, from the 1.5 s seek) and frame 90 (3.0 s, mid-animation
    # for the burst / wiggle presets, rendered in-stream so the frame
    # counter is really 90).
    # Step 0 lock (2026-12-22): the 40 approved v05 presets below were verified
    # against their outputvideos/model-pfx-*.mp4 finals at true source frames 0
    # and 90 (fresh in-stream render vs decoded final, MAE 5.5-20.2, in line with
    # the locked v4 presets at 14-18). Do not retune them.
    # Held, NOT locked: PFX-glitchdiffusion and PFX-glitchdiffusion-extreme.
    # Fresh renders score MAE 44-47 at both frames (frame alignment confirmed),
    # so their finals do not match the current recipes. No retune attempted;
    # see plans/dot.fx-particlefx/HANDOFF.md.
    # Step 5a lock (2026-12-22): the three approved -x looks and the two
    # soft presets baked from the v16/v18 approved centre panels. Hashes
    # generated only for these five, frame 0 and frame 90, per-frame as
    # above; no existing hash changed.
    # Step 5b lock (2026-12-22): PFX-matrix-dots only (definition in
    # 4611a8f). Hashes generated only for this one, frame 0 and frame 90,
    # per-frame as above; no existing hash changed.
    # Step 5c lock (2026-12-22): PFX-modulation-waves only (definition in
    # a3f3644, approved v23). Hashes generated only for this one, frame 0
    # and frame 90, per-frame as above; no existing hash changed.
    # 2026-12-31 lock: the six looks the user picked after the overnight run
    # (dots small/medium/large, lines-fine, strings, strings-hot). Hashes
    # generated only for these, frame 0 and frame 90; none other changed.
    # 2026-12-31 lock: PFX-glow-strings (user accepted the clip).
    for p in PFX-transition PFX-red PFX-pink PFX-chromatic PFX-trippy PFX-bluehologram PFX-bluehologram-glitch PFX-bluedisplace PFX-classicdisplace PFX-matrixglitch PFX-corrupt PFX-modulation PFX-chromaticmod PFX-hyperdrive PFX-matrixparticle PFX-glitchycolor PFX-data PFX-blue-depthscan PFX-matrix-depthscan PFX-bluehologram-v2 PFX-blueparticle-v1 PFX-blueparticle-v2 PFX-matrixparticleholo-v1 PFX-matrixparticleholo-v2 PFX-corrupt-holo PFX-matrix-corrupt PFX-glitchy-holo PFX-radialglitch PFX-radialglitch-v2 PFX-glitter PFX-thermal PFX-cyber PFX-heatwave PFX-lava PFX-magma PFX-matrix PFX-matrixscan PFX-mono PFX-orange PFX-particle PFX-particle-static PFX-phantom PFX-pink-static PFX-purple PFX-rawmono PFX-trippy-v1 PFX-trippy-v2 PFX-trippy-v3 PFX-ultraviolet PFX-blue-glitchdisplace PFX-brightness-glitchdisplace PFX-chromatic-displace PFX-chromatic-glitchdisplace PFX-chromatic-glitchholo PFX-classic-glitchdisplace PFX-classicdisplace-addon PFX-classicdisplace-v2 PFX-matrix-x PFX-modulation-x PFX-glitch-x PFX-matrix-soft PFX-modulation-soft PFX-matrix-dots PFX-modulation-waves PFX-dots-small PFX-dots-medium PFX-dots-large PFX-lines-fine PFX-strings PFX-strings-hot PFX-glow-strings; do
        for fr in frame frame90; do
            if [ "$fr" = frame ]; then
                h1=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/frame.raw" 2>/dev/null \
                    | shasum -a 256 | cut -d' ' -f1)
                echo "look-$p $h1" >> "$tmp"
            else
                h1=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/stream90.raw" 2>/dev/null \
                    | tail -c $((W * H * 3)) | shasum -a 256 | cut -d' ' -f1)
                echo "look-${p}90 $h1" >> "$tmp"
            fi
        done
    done
    mv "$tmp" "$ROOT/tests/golden.sha256"; echo "updated tests/golden.sha256"; cat "$ROOT/tests/golden.sha256"
    exit 0
fi

# Check path: parallel, 8 jobs, every hash rendered twice.
build || exit 1
export ROOT T W H
T=$(mktemp -d /tmp/golden.XXXXXX); trap 'rm -rf "$T"' EXIT
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" -frames:v 1 -f rawvideo -pix_fmt rgb24 "$T/frame.raw" || exit 1
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -t 3.0333 -i "$INPUT" -f rawvideo -pix_fmt rgb24 "$T/stream90.raw" || exit 1
# Warm the recipe clip cache serially so parallel workers do not decode
# the same filter into the same .tmp file at once.
while read -r n; do
    clip_raw "$(recipe_filter "$n")" >/dev/null || exit 1
done < <(awk '!/^#/ && NF==2 && $1 !~ /^look-/ {print $1}' "$ROOT/tests/golden.sha256")
one() {
    n=$1; . "$ROOT/tests/lib.sh"; want=$(golden_hash "$n")
    r() {
        case "$n" in
        look-*) p=${n#look-}
            if [ "${p%90}" != "$p" ]; then "$ROOT/dotpipe/dotpipe" -w $W -h $H --fps 30 --look "${p%90}" < "$T/stream90.raw" 2>/dev/null | tail -c $((W*H*3)) | shasum -a 256 | cut -d' ' -f1
            else "$ROOT/dotpipe/dotpipe" -w $W -h $H --fps 30 --look "$p" < "$T/frame.raw" 2>/dev/null | shasum -a 256 | cut -d' ' -f1; fi ;;
        *) run_hash "$(recipe_filter "$n")" $(recipe_flags "$n") ;;
        esac; }
    a=$(r); b=$(r)
    if [ -n "$want" ] && [ "$a" = "$want" ] && [ "$b" = "$want" ]; then echo "PASS: golden $n"; else echo "FAIL: golden $n ($a / $b != $want)"; fi
}
export -f one
awk '!/^#/ && NF==2 {print $1}' "$ROOT/tests/golden.sha256" | tee "$T/names" | xargs -P 8 -I{} bash -c 'one {}' > "$T/out"
grep '^FAIL' "$T/out" || true
pass=$(grep -c '^PASS' "$T/out" || true); total=$(wc -l < "$T/names" | tr -d ' ')
echo "golden: $pass of $total match"; [ "$pass" = "$total" ] && [ "$total" -gt 0 ]
