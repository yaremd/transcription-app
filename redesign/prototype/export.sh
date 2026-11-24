#!/bin/bash
# After shoot-all.sh: prepares what leaves this folder.
#   .build/shots/details/     six close-ups for the design canvas (2x pixels)
#   ../previews/native/       the twelve screens at 1x, kept in the branch
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
shots="$here/.build/shots"
details="$shots/details"
previews="$here/../previews/native"
mkdir -p "$details" "$previews"

detail() { # name source x y w h   (window points; the captures are 2x)
  "$here/.build/crop" "$shots/$2.png" "$details/$1.png" $(($3 * 2)) $(($4 * 2)) $(($5 * 2)) $(($6 * 2)) >/dev/null \
    || echo "FAIL $1"
}
detail capsule-mark    home-light  312 690 300 108
detail capsule-action  home-dark   690 690 300 108
detail capsule-live    live-light  312 690 300 108
detail actions         notes-dark  372 655 300 108
detail window-buttons  notes-light   0   0 300 108
detail sheet-switch    ask-dark    930   8 300 108

for screen in home live notes ask meetings firstrun; do
  for appearance in light dark; do
    cp "$shots/1x/$screen-$appearance.png" "$previews/$screen-$appearance.png" || echo "FAIL $screen-$appearance"
  done
done
echo "details: $(ls "$details" | wc -l | tr -d ' ')  previews: $(ls "$previews" | wc -l | tr -d ' ')"
du -sh "$previews" | cut -f1
