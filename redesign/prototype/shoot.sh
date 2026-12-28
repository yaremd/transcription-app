#!/bin/bash
# Photographs the prototype's screens, in light and dark, into .build/shots (2x).
#
#   shoot.sh                      every screen, from behind other windows
#   shoot.sh home notes           only these
#   SEAL_PROTO_FRONT=1 shoot.sh   as the front window, for about a second a
#                                 picture: system glass is only fully lit there
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
shots="$here/.build/shots"
mkdir -p "$shots"
names=("$@")
if [ ${#names[@]} -eq 0 ]; then
  names=(firstrun home soon search todo ahead start live saidsofar writing done donesaid doneask donemenu doneshare homeafter elsewhere beside notes transcript ask day menu share menulive)
fi
list=""
for name in "${names[@]}"; do
  for look in light dark; do
    rm -f "$shots/$name-$look.png"
    list="$list${list:+,}$name:$look"
  done
done
SEAL_PROTO_SHOTS="$list" SEAL_PROTO_OUT="$shots" \
  SEAL_PROTO_PICTURES="$repo/Support/Assets.xcassets/SealListening.imageset" \
  SEAL_PROTO_FRONT="${SEAL_PROTO_FRONT:-0}" "$here/.build/SealPrototype"
