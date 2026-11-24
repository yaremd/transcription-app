#!/bin/bash
# Cuts close-ups out of the 2x captures, light above dark, for checking details
# at full pixel size. Writes .build/shots/zoom/<name>.png.
#
#   crops.sh                       the standard set
#   crops.sh <name> <screen> <x> <y> <w> <h>    one extra close-up (window points)
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
shots="$here/.build/shots"
zoom="$shots/zoom"
mkdir -p "$zoom"

cut() { # name screen x y w h
  "$here/.build/zoom" "$zoom/$1.png" "$3" "$4" "$5" "$6" \
    "$shots/$2-light.png" "$shots/$2-dark.png" >/dev/null || echo "FAIL $1"
}

if [ $# -eq 6 ]; then
  cut "$@"
  echo "$zoom/$1.png"
  exit 0
fi

# The window's own corners and buttons.
cut home-topleft      home     0   0 340 110
cut home-topright     home   940   0 340 110
cut notes-topleft     notes    0   0 340 110
cut notes-topright    notes  940   0 340 110
# The capsule on each screen.
cut home-capsule      home   300 700 680  96
cut live-capsule      live   300 700 680  96
cut notes-capsule     notes  320 652 640 140
cut ask-capsule       ask    200 700 520  96
cut firstrun-capsule  firstrun 370 700 540 96
# The pup, the floe and the water.
cut home-scene        home   420 520 660 200
cut live-scene        live   420 500 660 220
cut notes-scene       notes  940 560 340 240
cut ask-scene         ask    590 560 340 240
cut firstrun-scene    firstrun 880 560 400 240
# Writing.
cut home-text         home   290  70 700 290
cut live-text         live   290  70 700 250
cut notes-text-top    notes  290  60 700 240
cut notes-text-lists  notes  290 300 700 220
cut firstrun-steps    firstrun 290 210 700 220
# Sheets.
cut ask-sheet-top     ask    922   0 358 330
cut ask-sheet-bottom  ask    922 320 358 480
cut meetings-top      meetings 0   0 400 330
cut meetings-bottom   meetings 0 330 400 470
ls "$zoom" | wc -l | tr -d ' '
