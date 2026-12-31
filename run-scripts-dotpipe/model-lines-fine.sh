#!/bin/sh
# model-lines-fine.sh — the fine Lines look (PFX-lines-fine) on model.mp4 via looks/render.sh.
#
# Usage:  sh run-scripts-dotpipe/model-lines-fine.sh [-i input] [-o output]
#         (defaults: inputvideos/model.mp4 -> outputvideos/model-lines-fine.mp4)
exec sh "$(dirname "$0")/../looks/render.sh" PFX-lines-fine outputvideos/model-lines-fine.mp4 "$@"
