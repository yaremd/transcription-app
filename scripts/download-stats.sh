#!/usr/bin/env bash
# The real download numbers: how many times each release's Seal.dmg was
# fetched from GitHub. PostHog's download_clicked counts clicks on the website;
# this counts the file itself — including links shared elsewhere, and Sparkle
# updates if the appcast points at the same asset. Compare the two.
#
# Usage: scripts/download-stats.sh     (needs `gh` signed in)
set -euo pipefail
REPO=yaremd/transcription-app

gh api "repos/$REPO/releases?per_page=100" --jq '
  [ .[] | { tag: .tag_name, date: .published_at[:10],
            n: ([ .assets[] | select(.name | endswith(".dmg")) | .download_count ] | add // 0) } ]
  | (.[] | "\(.tag)\t\(.date)\t\(.n)"),
    "TOTAL\t\t\([.[].n] | add)"'
