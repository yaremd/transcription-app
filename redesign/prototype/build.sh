#!/bin/bash
# Builds the prototype into redesign/prototype/.build/SealPrototype.
# It is compiled together with the app's own Sources/Theme.swift, so its colours
# and reading type are the app's. Needs the macOS 26 SDK or later.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
mkdir -p "$here/.build"
sdk="$(DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}" xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos26.0 -sdk "$sdk" \
  "$repo/Sources/Theme.swift" \
  "$here/Content.swift" "$here/Stage.swift" "$here/Pieces.swift" "$here/Screens.swift" "$here/MenuCamera.swift" "$here/App.swift" \
  -o "$here/.build/SealPrototype"
echo "built: $here/.build/SealPrototype"
