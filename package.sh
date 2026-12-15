#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
folder="$stage/Pinch"
mkdir -p "$folder" dist
# Keep local development certificates out of distributable archives.
PINCH_SIGN_IDENTITY=- ./build.sh "$folder/Pinch.app"
xcrun swiftc -O -target arm64-apple-macos26.0 Shortcut.swift -o "$folder/PinchShortcut"
codesign --force --sign - --identifier local.pinch.shortcut "$folder/PinchShortcut"
codesign --verify --strict "$folder/PinchShortcut"
cp Install.command Restore.command README.md Verification.md "$folder/"
archive="Pinch-v$version-macos-arm64.zip"
ditto --norsrc --noextattr -c -k --keepParent "$folder" "dist/$archive"
cd dist
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
