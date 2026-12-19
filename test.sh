#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
reference="${PINCH_REFERENCE:-}"
flags=(-O -whole-module-optimization -swift-version 5 -target arm64-apple-macos26.0)
xcrun swiftc "${flags[@]}" -typecheck Sources/*.swift
case "${1:-}" in
  outline)
    xcrun swiftc "${flags[@]}" Sources/{Selection,SelectionOutline,SelectionLens,WindowContour}.swift Sources/Media.swift Tests/Outline.swift -o "$tmp/Outline"
    cd "$tmp"
    ./Outline
    exit 0
    ;;
  ui)
    info="$PWD/Info.plist"
    xcrun swiftc "${flags[@]}" Sources/{App,CaptureEngine,CaptureTypes,Controls,SelectionLens,Media,MovieEditor,Options,RecordingPill,RecordingSession,Selection,SelectionOutline,StillCapture,Thumbnail,Toolbar,WindowPicker,WindowContour}.swift Tests/RecordingUI.swift -o "$tmp/RecordingUI"
    cd "$tmp"
    ./RecordingUI "$tmp/recording.mp4" "$info"
    ;;
  live)
    xcrun swiftc "${flags[@]}" Sources/{Media,CaptureEngine,CaptureTypes,RecordingSession,StillCapture,Toolbar}.swift Tests/Live.swift -o "$tmp/Live"
    cd "$tmp"
    ./Live
    ;;
  replay)
    [[ -f "$reference/CaptureEngine.swift" && -f "${2:-}" ]] || { echo "Set PINCH_REFERENCE to the ScreenSnapOverlay source directory and supply an HDR movie."; exit 1; }
    input="${2:A}"
    cat Sources/CaptureEngine.swift Tests/Replay.swift > "$tmp/Pinch.swift"
    cat "$reference/CaptureEngine.swift" Tests/Replay.swift > "$tmp/Reference.swift"
    xcrun swiftc "${flags[@]}" -parse-as-library Sources/{Media,CaptureTypes,RecordingSession}.swift "$tmp/Pinch.swift" -o "$tmp/Pinch"
    xcrun swiftc "${flags[@]}" -parse-as-library "$reference/CaptureOptions.swift" Tests/ReferenceUI.swift "$tmp/Reference.swift" -o "$tmp/Reference"
    cd "$tmp"
    for name in Pinch Reference; do
      "./$name" "$input" "$name.mp4" -compactHDR YES
      ffmpeg -v error -i "$name.mp4" -map 0:v -c copy -f hevc "$name.hevc"
    done
    for name in Pinch Reference; do
      ffmpeg -v error -i "$name.mp4" -map 0:v -c copy -bsf:v 'filter_units=pass_types=0-31' -f hevc "$name.vcl"
      ffmpeg -v error -i "$name.mp4" -map 0:v -fps_mode passthrough -enc_time_base demux -f hash -hash sha256 "$name.decoded"
      echo "$name" "$(cat "$name.decoded")" "$(wc -c < "$name.hevc") bytes"
    done
    shasum -a 256 *.vcl
    cmp Pinch.vcl Reference.vcl
    cmp Pinch.decoded Reference.decoded
    ;;
  '') exit 0 ;;
  *) echo "Usage: ./test.sh [live | ui | outline | replay HDR_MOVIE]"; exit 1 ;;
esac
for f in *.mp4; do
  ffprobe -v error -show_entries stream=codec_name,profile,width,height,color_transfer,duration,nb_frames:format=size "$f"
  ffmpeg -v error -xerror -i "$f" -fps_mode passthrough -enc_time_base demux -f null -
done
