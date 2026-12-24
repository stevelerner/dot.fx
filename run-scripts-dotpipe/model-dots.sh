#!/bin/sh
# model-dots.sh — the Dots look (PFX-matrix-dots) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-dots.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-dots.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-matrix-dots outputvideos/model-dots.mp4 "$@"
