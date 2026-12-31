#!/bin/bash
# tests/sanitize.sh: run every recipe flag set and every --look preset
# under AddressSanitizer + UndefinedBehaviorSanitizer (dotpipe/dotpipe-san,
# from `make sanitize`). PASS = exit 0, expected byte count, and no
# sanitizer error on stderr. Findings are reported, not fixed.
set -u
. "$(dirname "$0")/lib.sh"
(cd "$ROOT" && make sanitize) || exit 1
BIN="$ROOT/dotpipe/dotpipe-san"
fail=0
T=$(mktemp -d /tmp/sanitize.XXXXXX); trap 'rm -rf "$T"' EXIT
find_python

# The test must catch its own planted mistake: a read past an array,
# compiled with the same flags as dotpipe-san.
cat > "$T/oob.c" <<'EOF'
#include <stdio.h>
int main(int argc, char **argv) { int a[4] = {1, 2, 3, 4}; int i = argc > 1 ? 4 : 0; (void)argv; printf("%d\n", a[i]); return 0; }
EOF
cc -std=c99 -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined \
    -fno-sanitize-recover=all -Wall -Wextra -Werror -arch arm64 \
    -mmacosx-version-min=14.0 -o "$T/oob" "$T/oob.c" || exit 1
"$T/oob" x > /dev/null 2> "$T/oob.err"; oob_rc=$?
if [ "$oob_rc" -ne 0 ] && grep -qE 'ERROR: AddressSanitizer|runtime error:' "$T/oob.err"; then
    echo "PASS: planted out-of-bounds read is caught"
else
    echo "FAIL: planted out-of-bounds read not caught (exit $oob_rc)"; head -n 15 "$T/oob.err"; fail=1
fi

# Input: 3 raw RGB24 frames of a moving gradient, at both sizes.
"$PY" - "$T" <<'EOF'
import sys
import numpy as np
T = sys.argv[1]
for w, h in ((320, 240), (321, 241)):
    x = np.arange(w, dtype=np.int32); y = np.arange(h, dtype=np.int32)
    with open(f"{T}/in-{w}x{h}.raw", "wb") as f:
        for fr in range(3):
            frame = np.empty((h, w, 3), np.uint8)
            frame[..., 0] = (x[None, :] * 255 // max(w - 1, 1) + fr * 37) % 256
            frame[..., 1] = (y[:, None] * 255 // max(h - 1, 1) + fr * 61) % 256
            frame[..., 2] = ((x[None, :] + y[:, None]) * 255 // (w + h) + fr * 23) % 256
            f.write(frame.tobytes())
EOF

check_case() {
    local label="$1" w="$2" h="$3"; shift 3
    "$BIN" -w "$w" -h "$h" --fps 30 "$@" < "$T/in-${w}x${h}.raw" \
        > "$T/out.raw" 2> "$T/err.txt"
    local rc=$? want=$((3 * w * h * 3)) got reason=""
    got=$(wc -c < "$T/out.raw" | tr -d ' ')
    if [ "$rc" -ne 0 ]; then reason="exit $rc"; fi
    if [ "$label" = "recipe:engravevap" ]; then
        # vapor writes extra frames: only a nonzero multiple of a frame
        if [ "$got" -eq 0 ] || [ $((got % (w * h * 3))) -ne 0 ]; then
            reason="${reason:+$reason; }vapor byte count $got not a nonzero multiple of $((w * h * 3))"
        fi
    elif [ "$got" -ne "$want" ]; then
        reason="${reason:+$reason; }byte count $got want $want"
    fi
    if grep -qE 'ERROR: AddressSanitizer|runtime error:' "$T/err.txt"; then
        reason="${reason:+$reason; }sanitizer error"
    fi
    if [ -z "$reason" ]; then
        echo "PASS: $label ${w}x${h}"
    else
        echo "FAIL: $label ${w}x${h}: $reason"
        head -n 15 "$T/err.txt"
        fail=1
    fi
}

for n in $(awk -F'|' '!/^#/ && NF==3 { k=$1; gsub(/ /,"",k); print k }' "$ROOT/tests/recipes.txt"); do
    for size in "320 240" "321 241"; do
        # shellcheck disable=SC2086
        check_case "recipe:$n" $size $(recipe_flags "$n")
    done
done

for p in $(awk '$1 ~ /^look-/ { n = substr($1, 6); names[n] = 1 } END { for (n in names) if (!(n ~ /90$/ && (substr(n, 1, length(n) - 2)) in names)) print n }' "$ROOT/tests/golden.sha256" | sort); do
    for size in "320 240" "321 241"; do
        check_case "look:$p" $size --look "$p"
    done
done
exit $fail
