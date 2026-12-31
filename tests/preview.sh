#!/bin/bash
# tests/preview.sh: tools/preview.sh with a fake PLAYER (no window).
# The fake player reads $LOOPS chunks of one clip, hashes each, exits;
# preview must then end, keep last good settings on bad edits, and
# pick up valid edits on the next loop.
set -u
export DOTFX_TEST_CACHE=/tmp/dotfx-looks
. "$(dirname "$0")/lib.sh"
build || exit 1
fail=0
T=$(mktemp -d /tmp/preview-test.XXXXXX); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/tmp"
export TMPDIR="$T/tmp"

cat > "$T/player.py" <<'EOF'
#!/usr/bin/env python3
import hashlib, os, sys
chunk = int(os.environ["CLIPBYTES"]); loops = int(os.environ["LOOPS"])
with open(os.environ["HASHLOG"], "a") as log:
    for _ in range(loops):
        data = b""
        while len(data) < chunk:
            part = sys.stdin.buffer.read(chunk - len(data))
            if not part:
                break
            data += part
        log.write(hashlib.sha256(data).hexdigest() + " " + str(len(data)) + "\n")
        log.flush()
        if len(data) < chunk:
            break
EOF
chmod +x "$T/player.py"
export PLAYER="$T/player.py"
export CLIPBYTES=$((720 * 1280 * 3 * 30))  # -t 1 at 30 fps

printf -- '--look PFX-halftone\n--look-set matte.level=0\n' > "$T/good1.txt"
printf -- '--look PFX-matrix-dots\n--look-set matte.level=0\n' > "$T/good2.txt"
printf -- '--look PFX-nope\n' > "$T/bad.txt"

check() { # name, condition...
  local name=$1; shift
  if "$@"; then echo "PASS: $name"; else echo "FAIL: $name"; fail=1; fi
}

# Run preview in the background; return its exit status (0 if it
# exits within $2 seconds).
wait_exit() { # pid seconds -> 0 if exited in time
  local i
  for ((i = 0; i < $2 * 10; i++)); do
    kill -0 "$1" 2>/dev/null || return 0
    sleep 0.1
  done
  return 1
}

# 1) three identical loops, ends within 10 s, temp folder gone.
export LOOPS=3 HASHLOG="$T/h1.log"; rm -f "$HASHLOG"
tools/preview.sh -t 1 "$T/good1.txt" > "$T/out1" 2> "$T/err1" &
pid=$!
if wait_exit "$pid" 10; then wait "$pid"; rc=$?; else kill "$pid" 2>/dev/null; rc=124; fi
check "three-loop run exits 0 within 10 s" [ "$rc" = 0 ]
check "temp folder gone afterwards" [ -z "$(ls -A "$TMPDIR" 2>/dev/null)" ]
if [ -s "$HASHLOG" ]; then
  n=$(wc -l < "$HASHLOG" | tr -d ' '); uniq=$(awk '{print $1}' "$HASHLOG" | sort -u | wc -l | tr -d ' ')
  check "three loops recorded" [ "$n" = 3 ]
  check "all three loops identical" [ "$uniq" = 1 ]
  check "each loop is one clip" [ "$(awk '$2 != '"$CLIPBYTES"' {bad=1} END {exit bad}' "$HASHLOG"; echo $?)" = 0 ]
else
  echo "FAIL: no loop hashes recorded"; fail=1
fi

# 2) bad settings at the start: non-zero, dotpipe's message shown.
tools/preview.sh -t 1 "$T/bad.txt" > "$T/out2" 2> "$T/err2"; rc=$?
check "bad settings at start exits non-zero" [ "$rc" != 0 ]
check "bad settings at start shows dotpipe message" grep -q "unknown preset" "$T/err2"

# 3) settings changed to bad during the run: output continues, unchanged.
cp "$T/good1.txt" "$T/swap.txt"
export LOOPS=4 HASHLOG="$T/h3.log"; rm -f "$HASHLOG"
tools/preview.sh -t 1 "$T/swap.txt" > "$T/out3" 2> "$T/err3" &
pid=$!
while [ ! -s "$HASHLOG" ]; do sleep 0.05; done
cp "$T/bad.txt" "$T/swap.txt"
if wait_exit "$pid" 20; then wait "$pid"; rc=$?; else kill "$pid" 2>/dev/null; rc=124; fi
check "bad edit during run still exits 0" [ "$rc" = 0 ]
if [ -s "$HASHLOG" ]; then
  n=$(wc -l < "$HASHLOG" | tr -d ' '); uniq=$(awk '{print $1}' "$HASHLOG" | sort -u | wc -l | tr -d ' ')
  check "bad edit: loops all recorded" [ "$n" -ge 3 ]
  check "bad edit: output unchanged (last good kept)" [ "$uniq" = 1 ]
else
  echo "FAIL: no loop hashes after bad edit"; fail=1
fi

# 4) settings changed to another valid look: output changes.
cp "$T/good1.txt" "$T/swap.txt"
export LOOPS=4 HASHLOG="$T/h4.log"; rm -f "$HASHLOG"
tools/preview.sh -t 1 "$T/swap.txt" > "$T/out4" 2> "$T/err4" &
pid=$!
while [ ! -s "$HASHLOG" ]; do sleep 0.05; done
cp "$T/good2.txt" "$T/swap.txt"
if wait_exit "$pid" 20; then wait "$pid"; rc=$?; else kill "$pid" 2>/dev/null; rc=124; fi
check "valid edit during run exits 0" [ "$rc" = 0 ]
if [ -s "$HASHLOG" ]; then
  uniq=$(awk '{print $1}' "$HASHLOG" | sort -u | wc -l | tr -d ' ')
  check "valid edit: output changes" [ "$uniq" -ge 2 ]
else
  echo "FAIL: no loop hashes after valid edit"; fail=1
fi
exit $fail
