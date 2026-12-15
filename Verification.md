# Verification

Run the commands from the project root. The build check works without screen access. The visual and recording tests require a logged-in Mac with screen recording access for the launching process. Install ffmpeg and ffprobe for movie validation.

| Command | Coverage |
|---|---|
| `./test.sh` | Type-check the Swift sources for Apple silicon and macOS 26 |
| `./test.sh outline` | Check edge colors, transparency and sample order over 45 high-contrast positions at 1× and 2×, sample the glow in SDR and HDR, and interrupt window transitions |
| `./test.sh ui` | Check all 12 Services entries, saving a test window to the clipboard or to a file, Full Quality settings, live refraction during a continuous drag in both directions, rapid resizes and a minimum-size selection, pointer routing, region movement and resizing, the recording pill, thumbnails and trimming |
| `./test.sh live` | Record a generated test window in SDR and HDR, verify native and capped dimensions, inspect codecs and decode all frames |
| `./test.sh replay /path/to/movie.mp4` | Compare the Smaller File writer against ScreenSnapOverlay on identical decoded HDR frames |

For the optional replay, set `PINCH_REFERENCE` to the source directory containing the original ScreenSnapOverlay CaptureEngine.swift and CaptureOptions.swift. The test uses the same timestamps, omits audio and waits for writer capacity. It compares the encoded picture payloads and decoded pixels. Replaying a file measures encoder parity for those frames. It cannot predict file sizes for different desktop activity.

The interactive tests briefly show test windows. Test media is temporary. A live recording can deliver fewer frames than its frame-rate ceiling, particularly on static screens.
