#!/bin/sh
# model-dots-small.sh — the small Dots look (PFX-dots-small) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-dots-small.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-dots-small.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-dots-small outputvideos/model-dots-small.mp4 "$@"
