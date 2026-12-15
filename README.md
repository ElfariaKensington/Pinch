# Pinch

A native screen recorder and screenshot tool for Apple silicon Macs running macOS 26 or later. Press **⇧⌘5** to capture a display, a window, or a region. Pinch uses AppKit, ScreenCaptureKit, Metal and AVFoundation. Recordings are encoded locally in one pass.

## Install

1. Download the macOS arm64 ZIP from a release or a successful **Build & Release** workflow run. If you downloaded a workflow artifact, extract the inner ZIP too.
2. Open the extracted Pinch folder. Keep the app, helper, and command files together. To update, finish your recording and press **⌘Q** while the Pinch toolbar is visible.
3. Run **Install.command** to install in `~/Applications`, launch at login, and assign **⇧⌘5** to Pinch. The installer saves the previous Screenshot toolbar setting and leaves the other screenshot shortcuts alone.
4. Allow Pinch in **System Settings → Privacy & Security → Screen & System Audio Recording**. Reopen the app if macOS asks. Microphone access is only needed for microphone recording.

Builds are ad hoc signed and have no Apple notarization. macOS may block a downloaded build or require fresh screen permission after an update. You can also build from source with Xcode and the macOS 26 SDK or newer.

To restore the previous shortcut, quit Pinch and run **Restore.command**. This also removes the login job. You can then delete the installed app. To revoke screen access, use System Settings.

## Assign shortcuts to individual modes

Open **System Settings → Keyboard → Keyboard Shortcuts → Services**. Under **General**, enable the **Pinch** actions you want. Double-click each shortcut field to assign an unused key combination.

| Screenshot | Clipboard only | Disk only |
|---|---|---|
| Screen | Pinch — Copy Entire Screen to Clipboard | Pinch — Save Entire Screen to Disk |
| Window | Pinch — Copy Selected Window to Clipboard | Pinch — Save Selected Window to Disk |
| Region | Pinch — Copy Selected Portion to Clipboard | Pinch — Save Selected Portion to Disk |

The toolbar shows **Copy** or **Save** for these shortcuts. The choice applies to the current screenshot only, even if you hold Control. **Save** uses your last selected folder or the Desktop by default. **Copy** leaves no file. Canceling or switching to recording clears the temporary choice.

The three **Capture** shortcuts use your usual **Save to** setting and support holding Control to copy. The three **Record** shortcuts open the corresponding recording tools.

A shortcut opens the toolbar with that mode selected. Press Return to confirm or Escape to cancel. **⇧⌘5** still toggles the toolbar. Services shortcuts depend on the foreground app supporting macOS Services.

## Choose a recording mode

Select one of the three recording tools and open **Options**.

| Goal | Settings |
|---|---|
| Smaller files | HDR → HDR Video Quality → Smaller File, with Resolution set to 1080p |
| Everyday recording | HDR, Higher Quality, up to 1440p at 30 fps by default |
| Sharper large captures | Choose the 2160p limit under Resolution |
| Maximum detail | Enable **Full Quality** for native resolution at up to 60 fps |

Full Quality works in SDR and HDR. It bypasses the resolution cap and requests the highest HEVC encoder quality. It can create much larger files and does not guarantee mathematically lossless video. Switching it off restores the earlier resolution and compression settings. The encoder rounds dimensions down to even pixel counts. Frame rate depends on screen changes and device capacity.

HDR movies use HEVC Main 10 with BT.2020 HLG. Regular SDR uses H.264 at a target of 7.5 Mbps. Full Quality SDR uses HEVC with BT.709. Movies use MP4 and include the pointer. Enabled audio uses AAC. The writer has a single audio input, so use one audio source at a time for predictable results. With audio disabled, a static final interval can be shorter in the movie than on screen.

## Select and capture

- Click a display or window to capture it. Drag a highlighted window to turn it into a movable region.
- Drag inside a region to move it. Drag any edge or corner to resize. Drag outside to draw another region. Double-click inside or press Return to start.
- Tab and Shift-Tab cycle tools. Space switches between window and region. Arrow keys move a region by one point, or ten with Shift. Escape cancels selection.
- For stills, hold Option to invert the window shadow setting. With the regular Capture tools, hold Control to copy to the clipboard. HDR screenshots use HEIC. SDR supports HEIC, JPEG and PNG.
- The recording pill in the menu bar shows elapsed time and Stop when clicked. **⇧⌘5** and **⌃⌘Esc** also stop a recording. Click the timer to cancel a countdown.
- Click a movie thumbnail to play, trim, share or delete it. Sweep right to dismiss. Hover pauses dismissal. Right-click for file actions. Stills open in the default viewer.

### Live outline and privacy

The screen stays live during selection. Pinch intercepts pointer input on each display. The rounded outline, colored HDR glow and refracted edges are only part of the selector. Capture uses the rectangular bounds of a single display, window or region.

A narrow glass bevel bends the live desktop along the inside of the HDR outline. Pinch draws all four edges from the same frame and moves them together with the outline and shading. The center stays transparent, even during a resize.

While the outline is visible, a temporary ScreenCaptureKit display stream supplies the glass effect. It excludes Pinch and audio, renders the inner border with Metal, and stops when selection closes. macOS can show its capture indicator during selection. Pinch keeps the preview in memory and saves no preview frames. **Reduce Transparency** disables the glass effect. **Reduce Motion** disables transitions.

## Build and release

Run `./build.sh` to create `build/Pinch.app`. Run `./Install.command` from the checkout to build and install. Run `./package.sh` to create a ZIP with the app, compiled shortcut helper, install and restore commands, and a separate SHA-256 checksum in `dist/`.

The **Build & Release** workflow checks and packages pushes to main and pull requests. To publish, run it manually from main and select **create_release**. The tag defaults to the version from Info.plist. A custom tag, title and prerelease flag are optional.

See [Verification](Verification.md) for local test commands. The compact capture pipeline is adapted from ScreenSnapOverlay.
