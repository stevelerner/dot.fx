#!/bin/bash
# tests/golden.sh: byte-identity gate for the approved looks.
# Renders each tests/recipes.txt recipe on the first 4 s of model.mp4 (CPU)
# and compares the raw-output sha256 to tests/golden.sha256.
# Also renders one fixed frame (1.5 s) of model.mp4 per approved --look
# preset (T1 T2 T3 T4 T5 T7, Metal only) and checks its sha256 plus
# repeat-run equality.
#
#   tests/golden.sh            check (exit 0 = all match)
#   tests/golden.sh --update   rewrite tests/golden.sha256 from the current tree
set -u
. "$(dirname "$0")/lib.sh"

build || exit 1
fail=0
tmp=$(mktemp); tmpdir=$(mktemp -d); trap 'rm -f "$tmp"; rm -rf "$tmpdir"' EXIT
for n in $(awk -F'|' '!/^#/ && NF==3 { k=$1; gsub(/ /,"",k); print k }' "$ROOT/tests/recipes.txt"); do
    # shellcheck disable=SC2046
    got=$(run_hash "$(recipe_filter "$n")" $(recipe_flags "$n"))
    echo "$n $got" >> "$tmp"
    if [ "${1:-}" != "--update" ]; then
        want=$(golden_hash "$n")
        if [ "$got" = "$want" ]; then echo "PASS: golden $n"; else echo "FAIL: golden $n ($got != $want)"; fail=1; fi
    fi
done
# Approved --look presets: one fixed frame, Metal only (no CPU fallback).
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" \
    -frames:v 1 -f rawvideo -pix_fmt rgb24 "$tmpdir/frame.raw" || exit 1
"$FFMPEG" -hide_banner -loglevel error -nostdin -y -t 3.0333 -i "$INPUT" \
    -f rawvideo -pix_fmt rgb24 "$tmpdir/stream90.raw" || exit 1
for p in T1 T2 T3 T4 T5 T7 T6 T6dash T6diffuse; do
    h1=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/frame.raw" 2>/dev/null \
        | shasum -a 256 | cut -d' ' -f1)
    if [ "${1:-}" = "--update" ]; then
        echo "look-$p $h1" >> "$tmp"
        continue
    fi
    h2=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/frame.raw" 2>/dev/null \
        | shasum -a 256 | cut -d' ' -f1)
    want=$(golden_hash "look-$p")
    if [ -n "$h1" ] && [ "$h1" = "$h2" ]; then echo "PASS: deterministic look-$p"; else echo "FAIL: deterministic look-$p ($h1 vs $h2)"; fail=1; fi
    if [ -n "$h1" ] && [ "$h1" = "$want" ]; then echo "PASS: golden look-$p"; else echo "FAIL: golden look-$p ($h1 != $want)"; fail=1; fi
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
for p in PFX-transition PFX-red PFX-pink PFX-chromatic PFX-trippy PFX-bluehologram PFX-bluehologram-glitch PFX-bluedisplace PFX-classicdisplace PFX-matrixglitch PFX-corrupt PFX-modulation PFX-chromaticmod PFX-hyperdrive PFX-matrixparticle PFX-glitchycolor PFX-data PFX-blue-depthscan PFX-matrix-depthscan PFX-bluehologram-v2 PFX-blueparticle-v1 PFX-blueparticle-v2 PFX-matrixparticleholo-v1 PFX-matrixparticleholo-v2 PFX-corrupt-holo PFX-matrix-corrupt PFX-glitchy-holo PFX-radialglitch PFX-radialglitch-v2 PFX-glitter PFX-thermal PFX-cyber PFX-heatwave PFX-lava PFX-magma PFX-matrix PFX-matrixscan PFX-mono PFX-orange PFX-particle PFX-particle-static PFX-phantom PFX-pink-static PFX-purple PFX-rawmono PFX-trippy-v1 PFX-trippy-v2 PFX-trippy-v3 PFX-ultraviolet PFX-blue-glitchdisplace PFX-brightness-glitchdisplace PFX-chromatic-displace PFX-chromatic-glitchdisplace PFX-chromatic-glitchholo PFX-classic-glitchdisplace PFX-classicdisplace-addon PFX-classicdisplace-v2 PFX-matrix-x PFX-modulation-x PFX-glitch-x PFX-matrix-soft PFX-modulation-soft PFX-matrix-dots PFX-modulation-waves; do
    for fr in frame frame90; do
        if [ "$fr" = frame ]; then
            h1=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/frame.raw" 2>/dev/null \
                | shasum -a 256 | cut -d' ' -f1)
            if [ "${1:-}" = "--update" ]; then
                echo "look-$p $h1" >> "$tmp"; continue
            fi
            h2=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/frame.raw" 2>/dev/null \
                | shasum -a 256 | cut -d' ' -f1)
        else
            h1=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/stream90.raw" 2>/dev/null \
                | tail -c $((W * H * 3)) | shasum -a 256 | cut -d' ' -f1)
            if [ "${1:-}" = "--update" ]; then
                echo "look-${p}90 $h1" >> "$tmp"; continue
            fi
            h2=$("$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$tmpdir/stream90.raw" 2>/dev/null \
                | tail -c $((W * H * 3)) | shasum -a 256 | cut -d' ' -f1)
        fi
        want=$(golden_hash "look-$p${fr#frame}")
        if [ -n "$h1" ] && [ "$h1" = "$h2" ]; then echo "PASS: deterministic look-$p${fr#frame}"; else echo "FAIL: deterministic look-$p${fr#frame} ($h1 vs $h2)"; fail=1; fi
        if [ -n "$h1" ] && [ "$h1" = "$want" ]; then echo "PASS: golden look-$p${fr#frame}"; else echo "FAIL: golden look-$p${fr#frame} ($h1 != $want)"; fail=1; fi
    done
done
if [ "${1:-}" = "--update" ]; then
    mv "$tmp" "$ROOT/tests/golden.sha256"; echo "updated tests/golden.sha256"; cat "$ROOT/tests/golden.sha256"
    exit 0
fi
exit $fail
