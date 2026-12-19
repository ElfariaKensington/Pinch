# Verification

Run the commands from the project root. The build check works without screen access. The visual and recording tests require a logged-in Mac with screen recording access for the launching process. Install ffmpeg and ffprobe for movie validation.

| Command | Coverage |
|---|---|
| `./test.sh` | Type-check the Swift sources for Apple silicon and macOS 26 |
| `./test.sh outline` | Check rectangular regions, asymmetric window contours, glass displacement, flat-field brightness, edge colors, transparency and sample order over 45 high-contrast positions at 1× and 2×, sample the glow in SDR and HDR, and verify rapid window changes snap to the final bounds |
| `./test.sh ui` | Check all nine Services entries, default and custom global shortcuts, disabled actions, reassignment, Carbon event dispatch, direct screen and window capture, capture on region release, Escape cancellation, cancellation during preparation, original region pixels after the source exits, window recording without the toolbar, Space in screenshot and recording modes, overlapping windows under a click-through overlay, a stationary pointer and small crossings in both directions at shared edges, selection on mouse-down, captured pixels on the clipboard and disk, Full Quality settings, live refraction during a continuous drag in both directions, rapid resizes and a minimum-size selection, pointer routing, region movement and resizing, the recording pill, thumbnails and HDR10 metadata after trimming |
| `./test.sh live` | Check HEIC base white and HDR highlights against the original exposure, record a test window in SDR and HDR at native and capped resolutions, check BT.2020 PQ tags, compare decoded luma and Apple player output for 1×, 2×, 3× and 5× white on an HDR display, inspect codecs and decode all frames |
| `./test.sh replay /path/to/movie.mp4` | Compare the Smaller File writer against ScreenSnapOverlay on identical decoded HDR frames |

For the optional replay, set `PINCH_REFERENCE` to the source directory containing the original ScreenSnapOverlay CaptureEngine.swift and CaptureOptions.swift. The test uses the same timestamps, omits audio and waits for writer capacity. It compares the encoded picture payloads and decoded pixels. Replaying a file measures encoder parity for those frames. The comparison requires a matching transfer function. A legacy HLG reference will differ from the current HDR10 output. It cannot predict file sizes for different desktop activity.

To check signing continuity, verify each signed build against the other build's designated requirement with `codesign --verify -R`. An ad hoc replacement for a certificate-signed build should fail the installer check before it changes the installed app.

The interactive tests briefly show test windows. Test media is temporary. A live recording can deliver fewer frames than its frame-rate ceiling, particularly on static screens.
