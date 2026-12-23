#!/bin/bash
# tests/08a-bluenoise.sh: tools/mkbluenoise.c builds, is deterministic, writes a
# header that compiles warning-free, and the tile has blue-noise properties.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/bn08a.XXXXXX); trap 'rm -rf "$T"' EXIT
fail=0
cc -std=c99 -O2 -Wall -Wextra -Werror -o "$T/mkbluenoise" "$ROOT/tools/mkbluenoise.c" -lm || { echo "FAIL: build tools/mkbluenoise.c"; exit 1; }
"$T/mkbluenoise" > "$T/a.h" || { echo "FAIL: tool exited non-zero"; exit 1; }
"$T/mkbluenoise" > "$T/b.h"
if cmp -s "$T/a.h" "$T/b.h"; then echo "PASS: deterministic"; else echo "FAIL: two runs differ"; fail=1; fi
grep -q 'static const uint16_t bluenoise64\[64 \* 64\]' "$T/a.h" \
    && echo "PASS: declaration" || { echo "FAIL: header lacks 'static const uint16_t bluenoise64[64 * 64]'"; fail=1; }
printf '#include <stdint.h>\n#include <stdlib.h>\n#include "%s"\nint use(void){return bluenoise64[0];}\n' "$T/a.h" > "$T/use.c"
cc -std=c99 -Wall -Wextra -Werror -c -o "$T/use.o" "$T/use.c" && echo "PASS: header compiles under -Werror" \
    || { echo "FAIL: header does not compile cleanly"; fail=1; }
cc -std=c99 -O2 -Wall -Wextra -Werror -include stdlib.h -include stdint.h -include "$T/a.h" \
    -o "$T/check" "$ROOT/tests/08a-bluenoise-check.c" -lm && "$T/check" || fail=1
exit $fail
