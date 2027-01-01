#!/bin/bash
# tests/golden.sh: byte-identity gate for the approved looks.
# Every line in tests/golden.sha256 (recipes: first 4 s of model.mp4;
# --look presets: the 1.5 s frame, or frame 90 of the 3.0333 s stream,
# Metal only) is rendered twice; both hashes must match the stored one.
#   tests/golden.sh            check, in parallel (8 jobs)
#   tests/golden.sh --update   rewrite tests/golden.sha256 from the current tree
# --update renders the names in file order, one after the other, and
# keeps comment lines. To add a look: put a line "look-NAME x" in the
# file and run --update. The check path is parallel and read-only.
set -u
. "$(dirname "$0")/lib.sh"

# hash_of NAME: sha256 of one golden render. Recipes go through run_hash;
# look-NAME hashes the fixed frame in $T/frame.raw, look-NAME90 hashes
# the last frame of $T/stream90.raw.
hash_of() {
    n=$1
    case "$n" in
    look-*)
        p=${n#look-}
        if [ "${p%90}" != "$p" ]; then "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "${p%90}" < "$T/stream90.raw" 2>/dev/null | tail -c $((W*H*3)) | shasum -a 256 | cut -d' ' -f1
        else "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 --look "$p" < "$T/frame.raw" 2>/dev/null | shasum -a 256 | cut -d' ' -f1; fi ;;
    *)
        run_hash "$(recipe_filter "$n")" $(recipe_flags "$n")
        ;;
    esac
}

if [ "${1:-}" = "--update" ]; then
    build || exit 1
    tmp=$(mktemp); T=$(mktemp -d); trap 'rm -f "$tmp"; rm -rf "$T"' EXIT
    "$FFMPEG" -hide_banner -loglevel error -nostdin -y -ss 1.5 -i "$INPUT" -frames:v 1 -f rawvideo -pix_fmt rgb24 "$T/frame.raw" || exit 1
    "$FFMPEG" -hide_banner -loglevel error -nostdin -y -t 3.0333 -i "$INPUT" -f rawvideo -pix_fmt rgb24 "$T/stream90.raw" || exit 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
        ''|'#'*) [ -n "$line" ] && printf '%s\n' "$line" >> "$tmp" ;;
        *)
            n=${line%% *}; got=$(hash_of "$n") || { echo "error: golden --update failed for $n" >&2; exit 1; }
            case "$got" in ''|e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855) echo "error: golden --update failed for $n" >&2; exit 1 ;; esac
            echo "$n $got" >> "$tmp" ;;
        esac
    done < "$ROOT/tests/golden.sha256"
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
    a=$(hash_of "$n"); b=$(hash_of "$n")
    if [ -n "$want" ] && [ "$a" = "$want" ] && [ "$b" = "$want" ]; then echo "PASS: golden $n"; else echo "FAIL: golden $n ($a / $b != $want)"; fi
}
export -f one hash_of
awk '!/^#/ && NF==2 {print $1}' "$ROOT/tests/golden.sha256" | tee "$T/names" | xargs -P 8 -I{} bash -c 'one {}' > "$T/out"
grep '^FAIL' "$T/out" || true
pass=$(grep -c '^PASS' "$T/out" || true); total=$(wc -l < "$T/names" | tr -d ' ')
echo "golden: $pass of $total match"; [ "$pass" = "$total" ] && [ "$total" -gt 0 ]
