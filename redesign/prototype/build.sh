#!/bin/bash
# Builds the H · Floe design prototype into redesign/prototype/.build/FloeProto.
# Needs the macOS 26 SDK or later (real Liquid Glass).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$here/.build"
xcrun swiftc -O -parse-as-library -target arm64-apple-macos26.0 \
  "$here/FloeProto.swift" "$here/Screens.swift" "$here/App.swift" -o "$here/.build/FloeProto" 2>&1
echo "built: $here/.build/FloeProto"
# The two small tools for looking at details; rebuilt only when missing or changed.
for tool in crop zoom; do
  if [ ! -x "$here/.build/$tool" ] || [ "$here/$tool.swift" -nt "$here/.build/$tool" ]; then
    xcrun swiftc -O "$here/$tool.swift" -o "$here/.build/$tool" 2>&1
    echo "built: $here/.build/$tool"
  fi
done
