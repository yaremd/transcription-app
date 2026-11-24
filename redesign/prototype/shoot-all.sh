#!/bin/bash
# Photographs prototype screens in light and dark, in ONE run, into
# .build/shots (2x) and .build/shots/1x (downscaled for quick viewing).
#
#   shoot-all.sh                 every screen, as the focused front window
#   shoot-all.sh home notes      only these screens
#   SEAL_PROTO_FRONT=0 shoot-all.sh   behind other windows (glass looks flat there)
#
# System glass only shows its highlights and refraction in the active window,
# so by default the window comes to the front for about a second per shot.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
shots="$here/.build/shots"
mkdir -p "$shots/1x"
screens=("$@")
if [ ${#screens[@]} -eq 0 ]; then screens=(home live notes ask meetings firstrun); fi
sequence=""
for screen in "${screens[@]}"; do
  for appearance in light dark; do
    rm -f "$shots/$screen-$appearance.png"
    sequence="$sequence${sequence:+,}$screen:$appearance"
  done
done
SEAL_PROTO_SEQUENCE="$sequence" SEAL_PROTO_OUTDIR="$shots" SEAL_PROTO_ASSETS="$repo/Brand" \
  SEAL_PROTO_FRONT="${SEAL_PROTO_FRONT:-2}" "$here/.build/FloeProto"
for screen in "${screens[@]}"; do
  for appearance in light dark; do
    out="$shots/$screen-$appearance.png"
    if [ -f "$out" ]; then
      sips -Z 1280 "$out" --out "$shots/1x/$screen-$appearance.png" >/dev/null 2>&1
      echo "ok   $screen-$appearance $(sips -g pixelWidth -g pixelHeight "$out" | awk '/pixel/{printf "%s ", $2}')"
    else
      echo "FAIL $screen-$appearance"
    fi
  done
done
