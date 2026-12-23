#!/bin/bash
# tests/look-00.sh: dotpipe --look scaffold. Empty stack is byte-identical,
# repeat runs byte-equal, unknown preset exits non-zero. Metal-only.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/look00.XXXXXX); trap 'rm -rf "$T"' EXIT
"$FFMPEG" -hide_banner -loglevel error -y -t 1 -i "$INPUT" -fps_mode passthrough \
    -f rawvideo -pix_fmt rgb24 "$T/in.raw" || exit 1

run_look() {  # <flags...> -> stdout raw
    "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 "$@" < "$T/in.raw" 2>"$T/err.log"
}
a=$(run_look --look none | shasum -a 256 | cut -d' ' -f1)
b=$(run_look --look none | shasum -a 256 | cut -d' ' -f1)
raw=$(shasum -a 256 < "$T/in.raw" | cut -d' ' -f1)
if [ -n "$a" ] && [ "$a" = "$raw" ]; then echo "PASS: --look none byte-identical to input"; else echo "FAIL: --look none: $a vs input $raw"; fail=1; fi
if [ -n "$a" ] && [ "$a" = "$b" ]; then echo "PASS: two --look none runs byte-equal"; else echo "FAIL: repeat runs differ: $a vs $b"; fail=1; fi
c=$(run_look --look-stack "" | shasum -a 256 | cut -d' ' -f1)
if [ -n "$c" ] && [ "$c" = "$raw" ]; then echo "PASS: --look-stack \"\" byte-identical"; else echo "FAIL: empty --look-stack: $c vs input $raw"; fail=1; fi
if run_look --look bogus > /dev/null 2>&1; then echo "FAIL: unknown preset accepted"; fail=1; else echo "PASS: unknown preset exits non-zero"; fi
exit $fail
