#!/bin/sh
# model-waves.sh — the Waves look (PFX-modulation-waves) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-waves.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-waves.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-modulation-waves outputvideos/model-waves.mp4 "$@"
