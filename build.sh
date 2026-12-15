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
# The public certificate fingerprint is local to this Mac. Never substitute
# an ad hoc signature if a configured identity is missing or unavailable.
identityFile="$HOME/Library/Application Support/Pinch/SigningIdentity"
installed="$HOME/Applications/Pinch.app"
identity="${PINCH_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -e "$identityFile" ]]; then
    identity=$(<"$identityFile")
    if [[ ${#identity} != 40 || "$identity" == *[^[:xdigit:]]* ]]; then
        echo "The local Pinch signing identity is invalid." >&2
        exit 1
    fi
fi
if [[ -z "$identity" && -d "$installed" ]]; then
    codesign --display --extract-certificates="$temp/cert" "$installed" 2>/dev/null
    if [[ -s "$temp/cert0" ]]; then
        identity=$(shasum -a 1 "$temp/cert0" | awk '{print $1}')
    fi
fi
codesign --force --sign "${identity:--}" --identifier local.pinch.capture "$bundle"
codesign --verify --deep --strict "$bundle"
if [[ -e "$target" && "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist" 2>/dev/null)" != local.pinch.capture ]]; then
  echo "Destination is occupied by something else." >&2
  exit 1
fi
ditto "$bundle" "$target"
codesign --verify --deep --strict "$target"
echo "Built $target"
