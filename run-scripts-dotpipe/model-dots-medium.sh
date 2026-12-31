#!/bin/sh
# model-dots-medium.sh — the medium Dots look (PFX-dots-medium) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-dots-medium.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-dots-medium.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-dots-medium outputvideos/model-dots-medium.mp4 "$@"
