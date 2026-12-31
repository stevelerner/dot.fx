#!/bin/sh
# model-lines-2x.sh — the double-size fine Lines look (PFX-lines-fine) on model.mp4 via looks/render.sh.
# The settings are in px, so they only look right at 1440 wide; that is why the width is fixed.
#
# Usage:  sh run-scripts-dotpipe/model-lines-2x.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-lines-2x.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-lines-fine outputvideos/model-lines-2x.mp4 -w 1440 -s "ccball.pitch_px=3.6 ccball.relief_r=10 ccball.relief_amp=300" "$@"
