#!/bin/sh
# model-strings.sh — the Shimmer look (PFX-strings) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-strings.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-strings.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-strings outputvideos/model-strings.mp4 "$@"
