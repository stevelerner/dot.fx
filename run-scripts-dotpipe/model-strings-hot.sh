#!/bin/sh
# model-strings-hot.sh — the hot Shimmer look (PFX-strings-hot) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-strings-hot.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-strings-hot.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-strings-hot outputvideos/model-strings-hot.mp4 "$@"
