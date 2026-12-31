# tests/lib.sh: shared helpers for the tests/ checks. Source it; don't run it.
#
#   build                              build dotpipe/dotpipe (direct cc, as tools/verify.sh);
#                                      SKIP_BUILD=1 returns 0 without rebuilding
#   clip_raw <filter|->                4 s of model.mp4 as raw RGB24 (cached); prints the path
#   run_hash <filter|-> <flags...>     sha256 of the Metal output for that clip and flags
#   recipe_filter <name>               stage-1 filter of a golden recipe
#   golden_hash <name>                 stored hash of a golden recipe
#   identity <name> <flags...>         PASS if <flags> reproduce golden <name> byte-for-byte
#   differs <name> <flags...>          PASS if <flags> do NOT reproduce golden <name>
#   deterministic <filter|-> <flags...> PASS if two Metal runs hash the same
#   verify <input> <flags...>        tools/verify.sh; PASS only on a real Metal PASS (repeat runs match)
#   find_python                      set PY to the first candidate that can `import numpy`
#
# Each check prints "PASS: ..." or "FAIL: ..." and returns 0/1. Tests count failures.

ROOT=$(cd "$(dirname "${BASH_SOURCE:-$0}")/.." && pwd)
FFMPEG=${FFMPEG:-/opt/homebrew/bin/ffmpeg}
CACHE=${DOTFX_TEST_CACHE:-/tmp/dotfx-tests}
INPUT="$ROOT/inputvideos/model.mp4"
W=720
H=1280
SECS=4
SRCS="dotpipe/dotpipe.c dotpipe/look_presets.c core/metal_fx.m core/matte.m core/fx_common.m core/fx_crt.m core/fx_vhs.m core/fx_stream.m"

find_python() {
    for cand in "${DOTFX_PYTHON:-}" \
        /Volumes/external/code/repos/plans/dot.fx-particlefx/.venv/bin/python \
        /Volumes/external/code/.venv/bin/python \
        /tmp/dotfx-venv/bin/python \
        python3; do
        [ -n "$cand" ] || continue
        if "$cand" -c 'import numpy' >/dev/null 2>&1; then
            PY="$cand"; return 0
        fi
    done
    echo "FAIL: no python with numpy, set DOTFX_PYTHON"; exit 1
}

build() {
    if [ "${SKIP_BUILD:-}" = 1 ]; then return 0; fi
    mkdir -p "$CACHE"
    (cd "$ROOT" && cc -arch arm64 -mmacosx-version-min=14.0 -std=c99 -O2 -Wall -Wextra -Werror -Icore -o dotpipe/dotpipe $SRCS \
        -lm -framework Metal -framework Foundation -framework Vision -framework CoreVideo) 2>"$CACHE/build.log" || {
        echo "FAIL: build"; cat "$CACHE/build.log"; return 1; }
}

clip_raw() {
    f=$1
    key=$(printf '%s' "$f" | shasum -a 256 | cut -c1-12)
    out="$CACHE/clip-$key.raw"
    if [ ! -s "$out" ]; then
        mkdir -p "$CACHE"
        if [ "$f" = "-" ]; then vf=""; else vf="-vf $f"; fi
        # shellcheck disable=SC2086
        "$FFMPEG" -hide_banner -loglevel error -y -t "$SECS" -i "$INPUT" -fps_mode passthrough \
            $vf -f rawvideo -pix_fmt rgb24 "$out.tmp" && mv "$out.tmp" "$out" || return 1
    fi
    echo "$out"
}

run_hash() {
    f=$1; shift
    raw=$(clip_raw "$f") || return 1
    RETROFX_BACKEND=metal "$ROOT/dotpipe/dotpipe" -w "$W" -h "$H" --fps 30 "$@" \
        < "$raw" 2>/dev/null | shasum -a 256 | cut -d' ' -f1
}

recipe_field() {
    awk -F'|' -v n="$1" -v c="$2" '!/^#/ { k=$1; gsub(/ /,"",k); if (k==n) { v=$c; sub(/^ +/,"",v); sub(/ +$/,"",v); print v } }' \
        "$ROOT/tests/recipes.txt"
}
recipe_filter() { recipe_field "$1" 2; }
recipe_flags()  { recipe_field "$1" 3; }

golden_hash() { awk -v n="$1" '$1==n { print $2 }' "$ROOT/tests/golden.sha256"; }

identity() {
    n=$1; shift
    want=$(golden_hash "$n")
    got=$(run_hash "$(recipe_filter "$n")" "$@")
    if [ -n "$want" ] && [ "$got" = "$want" ]; then echo "PASS: identity $n ($*)"; return 0; fi
    echo "FAIL: identity $n ($*): got $got want $want"; return 1
}

differs() {
    n=$1; shift
    want=$(golden_hash "$n")
    got=$(run_hash "$(recipe_filter "$n")" "$@")
    if [ -n "$got" ] && [ "$got" != "$want" ]; then echo "PASS: differs $n ($*)"; return 0; fi
    echo "FAIL: differs $n ($*): output equals golden"; return 1
}

deterministic() {
    f=$1; shift
    a=$(run_hash "$f" "$@"); b=$(run_hash "$f" "$@")
    if [ -n "$a" ] && [ "$a" = "$b" ]; then echo "PASS: deterministic ($*)"; return 0; fi
    echo "FAIL: deterministic ($*): $a vs $b"; return 1
}

verify() {
    in=$1; shift
    out=$("$ROOT/tools/verify.sh" "$in" "$@" 2>&1)
    verdict=$(printf '%s\n' "$out" | grep -E '^(PASS|FAIL)' | tail -1)
    case "$verdict" in
        PASS*) echo "PASS: verify ($*)"; return 0 ;;
        *) echo "FAIL: verify ($*): ${verdict:-no verdict}"; printf '%s\n' "$out" | tail -5; return 1 ;;
    esac
}
