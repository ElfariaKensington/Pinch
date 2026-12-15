#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
target="${1:-$PWD/build/Pinch.app}"
mkdir -p "${target:h}"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
bundle="$temp/Pinch.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$temp/Pinch.iconset"
cp Info.plist "$bundle/Contents/"
xcrun swift Icon.swift "$temp/Pinch.iconset"
iconutil -c icns "$temp/Pinch.iconset" -o "$bundle/Contents/Resources/Pinch.icns"
xcrun swiftc -O -whole-module-optimization -swift-version 5 -target arm64-apple-macos26.0 Sources/*.swift -o "$bundle/Contents/MacOS/Pinch"
codesign --force --sign - --identifier local.pinch.capture "$bundle"
codesign --verify --deep --strict "$bundle"
if [[ -e "$target" && "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist" 2>/dev/null)" != local.pinch.capture ]]; then
  echo "Destination is occupied by something else." >&2
  exit 1
fi
ditto "$bundle" "$target"
codesign --verify --deep --strict "$target"
echo "Built $target"
