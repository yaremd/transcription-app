#!/bin/bash
# Opens the prototype as a real window, to see the real glass and how it reacts.
#
#   run.sh                    starts on Home, in light
#   run.sh notes dark         starts on another screen, in dark
#
# In the window: left and right arrows change the screen, 1 to 6 jump to one,
# D switches light and dark, Cmd-Q quits.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
if [ ! -x "$here/.build/FloeProto" ]; then bash "$here/build.sh"; fi
SEAL_PROTO_LIVE=1 SEAL_PROTO_ASSETS="$repo/Brand" \
  SEAL_PROTO_SCREEN="${1:-home}" SEAL_PROTO_APPEARANCE="${2:-light}" \
  "$here/.build/FloeProto"
