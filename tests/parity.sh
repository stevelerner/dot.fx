#!/bin/bash
# tests/parity.sh <effect|all> [large|small]
# Reference (CPU worktree, always RETROFX_BACKEND=cpu) vs the new build
# (RETROFX_BACKEND=$PARITY_NEW_BACKEND, default $RETROFX_BACKEND, default
# metal) on the same raw frames, compared frame by frame by tools/rawdiff.
# Classes: A exact, B worst-frame mean<=0.25 and <=0.1% bytes off by >3,
# D (dotgate, dotportal, spacengrave, vapor) worst-frame >=95% bytes within
#   3 and mean<=1.0, plus repeat-run byte equality of the new build,
# C (swarm) SWARM_DEBUG alive within 3% or 5, velocity within 0.3 px,
# on every frame, plus repeat-run byte equality of the new build.
# Inputs: large = 90 frames 720x1280, small = 10 frames 642x362 (both).
# Reference: $PARITY_REF_DIR or $ROOT/../dotfx-cpu-ref (built via its own
# tests/lib.sh build; never edited). Missing reference = exit non-zero.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
REF=${PARITY_REF_DIR:-"$ROOT/../dotfx-cpu-ref"}
NEW_BACKEND=${PARITY_NEW_BACKEND:-${RETROFX_BACKEND:-metal}}
CACHE=${DOTFX_TEST_CACHE:-/tmp/dotfx-parity}
FFMPEG=${FFMPEG:-/opt/homebrew/bin/ffmpeg}
INPUT="$ROOT/inputvideos/model.mp4"
CASES="$ROOT/tests/parity-cases.txt"

want=${1:-}; size_arg=${2:-both}
case "$want" in ""|all) ;; *) grep -q -E "^$want[[:space:]]*\|" "$CASES" || { echo "parity: no cases for effect '$want'"; exit 2; } ;; esac
case "$size_arg" in large|small|both) ;; *) echo "parity: size must be large|small|both"; exit 2 ;; esac
[ -f "$REF/tests/lib.sh" ] || { echo "parity: reference worktree missing at $REF (git worktree add --detach ../dotfx-cpu-ref main)"; exit 1; }
[ -f "$INPUT" ] || { echo "parity: missing $INPUT"; exit 1; }

mkdir -p "$CACHE"
# Build new via its own lib.sh; build reference via its own lib.sh (subshell,
# so its ROOT does not clobber ours).
. "$ROOT/tests/lib.sh"
build || exit 1
( . "$REF/tests/lib.sh" && build ) || { echo "parity: reference build failed"; exit 1; }
cc -std=c99 -O2 -Wall -Wextra -Werror -o "$CACHE/rawdiff" "$ROOT/tools/rawdiff.c" || exit 1
REFBIN="$REF/dotpipe/dotpipe"; NEWBIN="$ROOT/dotpipe/dotpipe"; RAWD="$CACHE/rawdiff"

input_for() { # <filter> <large|small> -> path (cached)
    local filter=$1 sz=$2 key out
    key=$(printf '%s|%s' "$filter" "$sz" | shasum -a 256 | cut -c1-12)
    out="$CACHE/parity-in-$key.raw"
    if [ ! -s "$out" ]; then
        if [ "$sz" = large ]; then
            if [ "$filter" = "-" ]; then vf=""; else vf="-vf $filter"; fi
            "$FFMPEG" -hide_banner -loglevel error -y -nostdin -i "$INPUT" -fps_mode passthrough \
                $vf -frames:v 90 -f rawvideo -pix_fmt rgb24 "$out.tmp" && mv "$out.tmp" "$out" || return 1
        else
            if [ "$filter" = "-" ]; then vf="scale=642:362"; else vf="$filter,scale=642:362"; fi
            "$FFMPEG" -hide_banner -loglevel error -y -nostdin -i "$INPUT" -fps_mode passthrough \
                -vf "$vf" -frames:v 10 -f rawvideo -pix_fmt rgb24 "$out.tmp" && mv "$out.tmp" "$out" || return 1
        fi
    fi
    printf '%s' "$out"
}

run_one() { # <bin> <backend> <w> <h> <input> <output> <flags...> ; SWARM_DEBUG only when requested via env in caller
    local bin=$1 be=$2 w=$3 h=$4 in=$5 out=$6; shift 6
    RETROFX_BACKEND="$be" "$bin" -w "$w" -h "$h" --fps 30 "$@" < "$in" > "$out" 2>/dev/null
}

swarm_compare() { # <label> <w> <h> <input> <flags...>
    local label=$1 w=$2 h=$3 in=$4; shift 4
    local reff=$CACHE/swarm-ref.err newf=$CACHE/swarm-new.err repeat=$CACHE/swarm-repeat.out
    SWARM_DEBUG=1 RETROFX_BACKEND=cpu "$REFBIN" -w "$w" -h "$h" --fps 30 "$@" < "$in" > "$CACHE/swarm-ref.out" 2> "$reff" || { echo "FAIL: parity $label: reference run failed"; return 1; }
    SWARM_DEBUG=1 RETROFX_BACKEND="$NEW_BACKEND" "$NEWBIN" -w "$w" -h "$h" --fps 30 "$@" < "$in" > "$CACHE/swarm-new.out" 2> "$newf" || { echo "FAIL: parity $label: new run failed"; return 1; }
    RETROFX_BACKEND="$NEW_BACKEND" "$NEWBIN" -w "$w" -h "$h" --fps 30 "$@" < "$in" > "$repeat" 2>/dev/null || { echo "FAIL: parity $label: repeat run failed"; return 1; }
    if ! cmp -s "$CACHE/swarm-new.out" "$repeat"; then echo "FAIL: parity $label: new build not repeat-equal"; return 1; fi
    python3 - "$reff" "$newf" <<'EOF' || return 1
import re, sys
def rows(p):
    out=[]
    for l in open(p):
        m=re.search(r"swarm f=(\d+) alive=(\d+) vx=(-?[\d.]+) vy=(-?[\d.]+)", l)
        if m: out.append((int(m.group(1)), int(m.group(2)), float(m.group(3)), float(m.group(4))))
    return out
a,b=rows(sys.argv[1]), rows(sys.argv[2])
if len(a)!=len(b) or not a:
    print(f"FAIL: swarm debug lines {len(a)} vs {len(b)}"); sys.exit(1)
for x,y in zip(a,b):
    if abs(x[1]-y[1]) > max(5, 0.03*max(x[1],1)) or abs(x[2]-y[2])>0.3 or abs(x[3]-y[3])>0.3:
        print(f"FAIL: swarm frame {x[0]}: ref alive={x[1]} v=({x[2]},{x[3]}) vs new alive={y[1]} v=({y[2]},{y[3]})"); sys.exit(1)
print(f"PASS: parity swarm class C: {len(a)} frames alive/velocity within tolerance")
EOF
}

fail=0; total=0; passed=0
while IFS='|' read -r effect class label filter rest; do
    case "$effect" in ''|'#'*) continue ;; esac
    effect=$(printf '%s' "$effect" | tr -d '[:space:]'); class=$(printf '%s' "$class" | tr -d '[:space:]')
    label=$(printf '%s' "$label" | sed -e 's/^ *//' -e 's/ *$//')
    filter=$(printf '%s' "$filter" | sed -e 's/^ *//' -e 's/ *$//')
    [ "$want" = all ] || [ "$effect" = "$want" ] || continue
    read -ra flags <<< "$rest"
    for sz in large small; do
        case "$size_arg" in "$sz") ;; both) ;; *) continue ;; esac
        case "$sz" in large) w=720; h=1280 ;; small) w=642; h=362 ;; esac
        in=$(input_for "$filter" "$sz") || { echo "FAIL: parity $effect/$label/$sz: input generation failed"; fail=1; continue; }
        total=$((total+1))
        if [ "$class" = C ]; then
            if swarm_compare "$effect/$label/$sz" "$w" "$h" "$in" "${flags[@]}"; then passed=$((passed+1)); else fail=1; fi
            continue
        fi
        run_one "$REFBIN" cpu "$w" "$h" "$in" "$CACHE/parity-ref.out" "${flags[@]}" || { echo "FAIL: parity $effect/$label/$sz: reference run failed"; fail=1; continue; }
        run_one "$NEWBIN" "$NEW_BACKEND" "$w" "$h" "$in" "$CACHE/parity-new.out" "${flags[@]}" || { echo "FAIL: parity $effect/$label/$sz: new run failed"; fail=1; continue; }
        if [ "$class" = A ]; then
            if "$RAWD" -A "$w" "$h" "$CACHE/parity-ref.out" "$CACHE/parity-new.out"; then
                echo "PASS: parity $effect/$label/$sz (class A)"; passed=$((passed+1))
            else echo "FAIL: parity $effect/$label/$sz (class A)"; fail=1; fi
        elif [ "$class" = D ]; then
            run_one "$NEWBIN" "$NEW_BACKEND" "$w" "$h" "$in" "$CACHE/parity-repeat.out" "${flags[@]}" || { echo "FAIL: parity $effect/$label/$sz: repeat run failed"; fail=1; continue; }
            if ! cmp -s "$CACHE/parity-new.out" "$CACHE/parity-repeat.out"; then echo "FAIL: parity $effect/$label/$sz (class D): new build not repeat-equal"; fail=1; continue; fi
            if "$RAWD" -D "$w" "$h" "$CACHE/parity-ref.out" "$CACHE/parity-new.out"; then
                echo "PASS: parity $effect/$label/$sz (class D)"; passed=$((passed+1))
            else echo "FAIL: parity $effect/$label/$sz (class D)"; fail=1; fi
        else
            if "$RAWD" -B "$w" "$h" "$CACHE/parity-ref.out" "$CACHE/parity-new.out"; then
                echo "PASS: parity $effect/$label/$sz (class B)"; passed=$((passed+1))
            else echo "FAIL: parity $effect/$label/$sz (class B)"; fail=1; fi
        fi
    done
done < "$CASES"
echo "parity: $passed/$total passed"
exit $fail
