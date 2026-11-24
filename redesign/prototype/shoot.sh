#!/bin/bash
# Renders one prototype screen in a real window and saves a screenshot of that
# window only (never the screen). The window opens behind everything else and
# closes by itself.
#
#   shoot.sh <home|live|notes|ask|meetings|firstrun> <light|dark> <out.png>
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
screen="${1:-home}"; appearance="${2:-light}"; out="${3:-$here/.build/$screen-$appearance.png}"
mkdir -p "$(dirname "$out")"
rm -f "$out"
SEAL_PROTO_SCREEN="$screen" SEAL_PROTO_APPEARANCE="$appearance" SEAL_PROTO_OUT="$out" \
  SEAL_PROTO_ASSETS="$repo/Brand" SEAL_PROTO_FRONT="${SEAL_PROTO_FRONT:-0}" \
  "$here/.build/FloeProto"
if [ -f "$out" ]; then
  sips -g pixelWidth -g pixelHeight "$out" | tail -2 | tr '\n' ' '; echo " $out"
else
  echo "no screenshot was written: $out"; exit 1
fi
