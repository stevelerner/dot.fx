#!/bin/sh
# model-dots-large.sh — the large Dots look (PFX-dots-large) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-dots-large.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-dots-large.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-dots-large outputvideos/model-dots-large.mp4 "$@"
