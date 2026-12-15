#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
app="$HOME/Applications/Pinch.app"
if pgrep -f "^$app/Contents/MacOS/Pinch( |$)" >/dev/null; then
    echo "Stop any recording and press Shift-Command-5, then Command-Q to quit Pinch."
    exit 1
fi
if [[ -x ./PinchShortcut ]]; then
    ./PinchShortcut restore
else
    xcrun swift Shortcut.swift restore
fi
