#!/bin/bash
# tools/preview.sh — loop a short clip through dotpipe in a player window.
# Edit the settings file and the look updates on the next loop.
#
#   tools/preview.sh [-i input] [-s start] [-t seconds] settings.txt
#
# Defaults: inputvideos/model.mp4, start 0, 2 seconds. -t over 10 is
# refused (raw video is ~80 MB/s at 720x1280). Settings are ordinary
# dotpipe flags, one per line; lines starting with # are ignored.
# Bad settings keep the last good look; with none yet, exit non-zero.
# PLAYER, if set, replaces ffplay (used by tests/preview.sh).
set -eu
cd "$(dirname "$0")/.."
FFMPEG=${FFMPEG:-ffmpeg}
FFPROBE=${FFPROBE:-ffprobe}
PLAYER_CMD=${PLAYER:-ffplay}
IN=inputvideos/model.mp4; START=0; SECS=2
while getopts "i:s:t:" opt; do
  case $opt in
    i) IN=$OPTARG ;;
    s) START=$OPTARG ;;
    t) SECS=$OPTARG ;;
    *) echo "usage: [-i input] [-s start] [-t seconds] settings.txt" >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[ $# -eq 1 ] || { echo "usage: [-i input] [-s start] [-t seconds] settings.txt" >&2; exit 2; }
SETTINGS=$1
[ -f "$IN" ] || { echo "no such input: $IN" >&2; exit 1; }
[ -f "$SETTINGS" ] || { echo "no such settings file: $SETTINGS" >&2; exit 1; }
[ -x dotpipe/dotpipe ] || { echo "dotpipe isn't built: run make first" >&2; exit 1; }
case $SECS in ''|*[!0-9.]*) echo "-t must be a number of seconds" >&2; exit 2 ;; esac
[ "$(awk -v s="$SECS" 'BEGIN { print (s > 10) ? 1 : 0 }')" = 0 ] || {
  echo "-t over 10 refused" >&2; exit 2; }

probe() { "$FFPROBE" -v error -select_streams v:0 -show_entries "stream=$1" -of csv=p=0 "$IN"; }
W=$(probe width); H=$(probe height); R=$(probe r_frame_rate)
RF=$(awk -F/ '{ print ($2 == 0) ? $1 : $1 / $2 }' <<< "$R")

T=$(mktemp -d "${TMPDIR:-/tmp}/dotfx-preview.XXXXXX"); trap 'rm -rf "$T"' EXIT
"$FFMPEG" -nostdin -v error -ss "$START" -t "$SECS" -i "$IN" \
    -fps_mode passthrough -f rawvideo -pix_fmt rgb24 "$T/clip.raw"
dd if="$T/clip.raw" of="$T/first.raw" bs=$((W * H * 3)) count=1 2>/dev/null

# Filtered settings text: comment lines dropped, newlines collapsed.
settings_text() { grep -v '^[[:space:]]*#' "$SETTINGS" | tr '\n' ' '; }
# Split into words without glob expansion; never eval.
split_words() {
  set -f; read -ra WORDS <<< "$1"; set +f
}
# Test candidate words on the first frame inline in the loop below.

GOOD_TEXT=$(settings_text)
split_words "$GOOD_TEXT"
if ! ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" "${WORDS[@]}" \
      < "$T/first.raw" > /dev/null 2> "$T/err"; then
  cat "$T/err" >&2; exit 1
fi
GOOD_WORDS=("${WORDS[@]}"); LAST_BAD=""

# One player for every loop; when it closes, the pipe breaks and the
# loop ends with the script.
(
  while :; do
    new_text=$(settings_text)
    if [ "$new_text" != "$GOOD_TEXT" ]; then
      split_words "$new_text"
      if ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" "${WORDS[@]}" \
            < "$T/first.raw" > /dev/null 2> "$T/err"; then
        GOOD_TEXT=$new_text; GOOD_WORDS=("${WORDS[@]}")
      elif [ "$new_text" != "$LAST_BAD" ]; then
        echo "preview: keeping last good settings" >&2
        cat "$T/err" >&2; LAST_BAD=$new_text
      fi
    fi
    ./dotpipe/dotpipe -w "$W" -h "$H" --fps "$R" "${GOOD_WORDS[@]}" \
        < "$T/clip.raw" || break
  done
) | $PLAYER_CMD -loglevel error -f rawvideo -pixel_format rgb24 \
      -video_size "${W}x${H}" -framerate "$RF" -i -
