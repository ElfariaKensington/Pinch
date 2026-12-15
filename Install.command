#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
app="$HOME/Applications/Pinch.app"
if [[ -x ./PinchShortcut && -d ./Pinch.app ]]; then
    sourceApp="$PWD/Pinch.app"
    helper=("$PWD/PinchShortcut")
else
    ./build.sh
    sourceApp="$PWD/build/Pinch.app"
    helper=(xcrun swift Shortcut.swift)
fi
codesign --verify --deep --strict "$sourceApp"
[[ "$(plutil -extract CFBundleIdentifier raw "$sourceApp/Contents/Info.plist")" == local.pinch.capture ]]
if [[ -d "$app" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == local.pinch.capture ]] || { echo "Another app uses this name."; exit 1; }
    # Keep the identity macOS granted access to across local and ZIP updates.
    oldRequirement=$(codesign -d -r- "$app" 2>&1 | sed -n 's/^.*designated => //p')
    if [[ -z "$oldRequirement" ]]; then
        echo "Cannot verify the installed Pinch identity. The app was left unchanged." >&2
        exit 1
    fi
    if [[ "$oldRequirement" != cdhash\ * ]]; then
        newRequirement=$(codesign -d -r- "$sourceApp" 2>&1 | sed -n 's/^.*designated => //p')
        if [[ -z "$newRequirement" ]] ||
            ! codesign --verify --strict -R="$oldRequirement" "$sourceApp" 2>/dev/null ||
            ! codesign --verify --strict -R="$newRequirement" "$app" 2>/dev/null; then
            echo "This update changes the Pinch signing identity. Build from source with the same identity to keep screen access." >&2
            exit 1
        fi
    fi
    if pgrep -f "^$app/Contents/MacOS/Pinch( |$)" >/dev/null; then
        echo "Open the Pinch toolbar and press Command-Q before reinstalling."; exit 1
    fi
fi
mkdir -p "$HOME/Applications"
ditto "$sourceApp" "$app"
codesign --verify --strict "$app"
"${helper[@]}" install
sleep 1
defaults delete local.pinch.capture boundPID 2>/dev/null || true
open -g "$app" --args --background
for i in {1..40}; do
    pid=$(defaults read local.pinch.capture boundPID 2>/dev/null || true)
    if [[ -n "$pid" && "$pid" != 0 ]] && kill -0 "$pid" 2>/dev/null; then
        "${helper[@]}" login
        echo "Pinch is running. Press Shift-Command-5."
        exit 0
    fi
    sleep 0.2
done
echo "Pinch could not register the shortcut. Restoring the original setting."
"${helper[@]}" restore
exit 1
