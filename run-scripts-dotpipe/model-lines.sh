#!/bin/sh
# model-lines.sh — the Lines look (PFX-matrix-x) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-lines.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-lines.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-matrix-x outputvideos/model-lines.mp4 "$@"
