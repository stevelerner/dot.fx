#!/bin/sh
# model-glow-strings.sh — the glowing dots / strings-behind look (PFX-glow-strings) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-glow-strings.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-glow-strings.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-glow-strings outputvideos/model-glow-strings.mp4 "$@"
