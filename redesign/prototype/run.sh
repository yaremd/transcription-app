#!/bin/bash
# Opens the clickable version. D switches light and dark, Cmd-Q quits.
# Nothing is recorded: the conversation is invented and already written down.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[ -x "$here/.build/SealPrototype" ] || "$here/build.sh"
SEAL_PROTO_USE=1 \
SEAL_PROTO_PICTURES="$here/../../Support/Assets.xcassets/SealListening.imageset" \
  exec "$here/.build/SealPrototype"
