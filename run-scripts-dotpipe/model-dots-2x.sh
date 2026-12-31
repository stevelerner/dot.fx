#!/bin/sh
# model-dots-2x.sh — the double-size small Dots look (PFX-dots-small) on model.mp4 via looks/render.sh.
# The settings are in px, so they only look right at 1440 wide; that is why the width is fixed.
#
# Usage:  sh run-scripts-dotpipe/model-dots-2x.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-dots-2x.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-dots-small outputvideos/model-dots-2x.mp4 -w 1440 -s "ccball.pitch_px=6 ccball.relief_r=10 ccball.relief_amp=300" "$@"
