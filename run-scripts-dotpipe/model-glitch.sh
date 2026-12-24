#!/bin/sh
# model-glitch.sh — the Glitch look (PFX-glitch-x) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-glitch.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-glitch.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-glitch-x outputvideos/model-glitch.mp4 "$@"
