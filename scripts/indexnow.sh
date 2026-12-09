#!/usr/bin/env bash
# Tell Bing (and through it ChatGPT search, DuckDuckGo, Yandex…) that pages on
# sealformac.com changed, so they are recrawled in hours instead of weeks.
# Google does not use IndexNow; use Search Console's "Request indexing" there.
#
# Usage: scripts/indexnow.sh                 # every URL in docs/sitemap.xml
#        scripts/indexnow.sh https://sealformac.com/privacy/ ...
#
# The key is public by design: IndexNow proves ownership by fetching
# https://sealformac.com/<key>.txt, which lives in docs/. Run this after the
# change is live on GitHub Pages, not before.
set -euo pipefail
cd "$(dirname "$0")/.."

KEY=86b8216074598b62170e4dbe1cd9df6e
HOST=sealformac.com

if [ $# -gt 0 ]; then
  urls=("$@")
else
  mapfile -t urls < <(grep -o '<loc>[^<]*</loc>' docs/sitemap.xml | sed 's#</\?loc>##g')
fi

list=$(printf '"%s",' "${urls[@]}"); list="[${list%,}]"
body="{\"host\":\"$HOST\",\"key\":\"$KEY\",\"keyLocation\":\"https://$HOST/$KEY.txt\",\"urlList\":$list}"

code=$(curl -s -o /dev/stderr -w '%{http_code}' -X POST https://api.indexnow.org/indexnow \
  -H 'Content-Type: application/json; charset=utf-8' --data "$body")
echo
case "$code" in
  200|202) echo "IndexNow accepted ${#urls[@]} URL(s) (HTTP $code)." ;;
  *) echo "IndexNow returned HTTP $code" >&2; exit 1 ;;
esac
