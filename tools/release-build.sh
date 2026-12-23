#!/bin/sh
# release-build.sh — build an Apple silicon (arm64) dotpipe binary for
# a GitHub Release, so users can skip `make`.
#
# Usage:  sh tools/release-build.sh [version]
#         (default version: git describe --tags --always)
#
# Output: dist/dotpipe-<version>-macos-arm64          (the binary)
#         dist/dotpipe-<version>-macos-arm64.tar.gz   (binary + README)
#
# The binary is unsigned. macOS Gatekeeper quarantines downloaded files, so
# the first run needs (once):   xattr -d com.apple.quarantine dotpipe
# or right-click the file -> Open.
#
# Upload (from the repo root):
#   gh release create v0.1.0 dist/dotpipe-v0.1.0-macos-arm64.tar.gz \
#       --title "dotpipe for macOS (Apple silicon)" \
#       --notes "Download, extract, chmod +x dotpipe. Or: make"
set -eu

cd "$(dirname "$0")/.."

VER=${1:-$(git describe --tags --always 2>/dev/null || echo local)}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# -- build the arm64 binary (via the Makefile, flags stay single-sourced) --
make CC="cc -arch arm64" DOTPIPE="$TMP/dotpipe" "$TMP/dotpipe"

# -- strip and install -------------------------------------------------------
mkdir -p dist
strip "$TMP/dotpipe"
chmod +x "$TMP/dotpipe"
cp "$TMP/dotpipe" "dist/dotpipe-$VER-macos-arm64"

cat > "$TMP/README.txt" <<EOF
dotpipe $VER - macOS (Apple silicon, arm64)

  chmod +x dotpipe
  xattr -d com.apple.quarantine dotpipe   # once, only if macOS complains
  ./dotpipe -w 1280 -h 720 --vignette 0.7 < in.raw > out.raw

Or build from source instead:  make
EOF

tar -czf "dist/dotpipe-$VER-macos-arm64.tar.gz" -C "$TMP" dotpipe README.txt

lipo -info "$TMP/dotpipe"
ls -la "dist/dotpipe-$VER-macos-arm64" "dist/dotpipe-$VER-macos-arm64.tar.gz"
