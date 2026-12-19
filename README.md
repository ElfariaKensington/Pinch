# Pinch

A native screen recorder and screenshot tool for Apple silicon Macs running macOS 26 or later. Press **⇧⌘5** to capture a display, a window, or a region. Pinch uses AppKit, ScreenCaptureKit, Metal and AVFoundation. Recordings are encoded locally in one pass.

## Install

1. Download the macOS arm64 ZIP from a release or a successful **Build & Release** workflow run. If you downloaded a workflow artifact, extract the inner ZIP too.
2. Open the extracted Pinch folder. Keep the app, helper, and command files together. To update, finish your recording and press **⌘Q** while the Pinch toolbar is visible.
3. Run **Install.command** to install in `~/Applications`, launch at login, and assign **⇧⌘5** to Pinch. The installer saves the previous Screenshot toolbar setting and leaves the other screenshot shortcuts alone.
4. Allow Pinch in **System Settings → Privacy & Security → Screen & System Audio Recording**. Reopen the app if macOS asks. Microphone access is only needed for microphone recording.

Release ZIPs are ad hoc signed and have no Apple notarization. macOS may block a downloaded build or require fresh screen permission after an update. You can also build from source with Xcode and the macOS 26 SDK or newer.

To restore the previous shortcut, quit Pinch and run **Restore.command**. This also removes the login job. You can then delete the installed app. To revoke screen access, use System Settings.

## Assign shortcuts to individual modes

Pinch includes four default screenshot shortcuts.

| Destination | Screen | Region |
|---|---|---|
| Clipboard | ⌘⇧3 | ⌘⇧4 |
| Disk | ⌃⌘⇧3 | ⌃⌘⇧4 |

Custom assignments take priority. If macOS already uses a combination, disable that combination under **Keyboard Shortcuts → Screenshots** or choose another key for Pinch.

Open **System Settings → Keyboard → Keyboard Shortcuts → Services**. Under **General**, enable the **Pinch** actions you want. Double-click each shortcut field to assign an unused key combination.

| Action | Screen | Window | Region |
|---|---|---|---|
| Capture to disk | Save the screen | Save a window | Save a region |
| Capture to clipboard | Copy the screen | Copy a window | Copy a region |
| Record to disk | Record the screen | Record a window | Record a region |

Each name starts with **Pinch** and ends with the target in parentheses, such as **Pinch — Capture to disk (Window)**.

- **Screen** captures or starts recording the display under the pointer immediately.
- **Window** captures or starts recording the window under the pointer immediately.
- **Region** shows a crosshair. Drag to select an area and release to capture or start recording. Press Space to select a window with a click, or Escape to cancel.

These shortcuts skip the toolbar and its timer. Disk actions use your selected folder or the Desktop by default. Clipboard actions leave no file. The shortcut determines the destination even when you hold Control.

**⇧⌘5** opens the regular toolbar with your saved mode, timer and **Save to** setting. During a recording, press **⇧⌘5** or **⌃⌘Esc** to stop. While Pinch is running, it registers enabled Services shortcuts globally, including in apps without a Services menu. Allow a few seconds after editing an assignment.

## Choose a recording mode

Select one of the three recording tools and open **Options**.

| Goal | Settings |
|---|---|
| Smaller files | HDR → HDR Video Quality → Smaller File, with Resolution set to 1080p |
| Everyday recording | HDR, Higher Quality, up to 1440p at 30 fps by default |
| Sharper large captures | Choose the 2160p limit under Resolution |
| Maximum detail | Enable **Full Quality** for native resolution at up to 60 fps |

Full Quality works in SDR and HDR. It bypasses the resolution cap and requests the highest HEVC encoder quality. It can create much larger files and does not guarantee mathematically lossless video. Switching it off restores the earlier resolution and compression settings. The encoder rounds dimensions down to even pixel counts. Frame rate depends on screen changes and device capacity.

Pinch records HDR10 video in HEVC Main 10 with BT.2020 primaries and PQ transfer. It preserves highlights above SDR white and requests metadata that keeps SDR content at its reference brightness. Regular SDR uses H.264 at a target of 7.5 Mbps. Full Quality SDR uses HEVC with BT.709. Movies use MP4 and include the pointer. Enabled audio uses AAC. The writer has a single audio input, so use one audio source at a time for predictable results. With audio disabled, a static final interval can be shorter in the movie than on screen.

## Select and capture

- Click a display or window to capture it. When windows overlap, click the visible part of the window you want. Drag a highlighted window to turn it into a movable region.
- Drag inside a region to move it. Drag any edge or corner to resize. Drag outside to draw another region. Double-click inside or press Return to start.
- Tab and Shift-Tab cycle tools. Space selects the window under the pointer and keeps the current screenshot or recording action. Pressing Space again stays in window mode. Arrow keys move a region by one point, or ten with Shift. Escape cancels selection.
- For stills, hold Option to invert the window shadow setting. With the regular Capture tools, hold Control to copy to the clipboard. HDR screenshots use HEIC. SDR supports HEIC, JPEG and PNG.
- The recording pill in the menu bar shows elapsed time and Stop when clicked. **⇧⌘5** and **⌃⌘Esc** also stop a recording. Click the timer to cancel a countdown.
- Click a movie thumbnail to play, trim, share or delete it. Sweep right to dismiss. Hover pauses dismissal. Right-click for file actions. Stills open in the default viewer.

### Capture timing and privacy

For a menu, tooltip or hover effect, display it first and press **⇧⌘4**. Wait for the crosshair, then drag around the area. Pinch takes a frame of each display before showing its selector. The selection and saved region use that same frame, even if the content underneath changes. To refresh the image, cancel and invoke the shortcut again.

The toolbar also takes an initial frame so you can switch from recording to an immediate screenshot. With a timer, Pinch takes the screenshot at the end of the countdown. Recording stays live. Pinch can preserve foreground pixels, but apps that poll the pointer can still change their own state while you select.

Window mode isolates a window. Immediate screenshots keep the original window order and bounds throughout selection. A two-point tolerance at shared edges prevents small pointer movements from switching targets. Click or press Return to confirm the highlight. Pinch also requests a separate image of the window under the pointer when the selector opens. It takes a fresh image if you choose a different window, change the window shadow or pointer setting, or if the original window image was unavailable. Use a region to include separate menus or popovers together with their parent window.

The selector uses nonactivating panels. With existing Accessibility access, Pinch can intercept pointer input during selection to keep outside clicks from reaching transient menus. Otherwise the panels handle pointer input directly. Selection frames stay in memory and are discarded when the selector closes, except for the selected output. Pinch does not continuously capture the desktop while idle.

Free selections have square corners and independent width and height. Window selections follow the outer silhouette measured from a shadowless window image. Until a contour is available, or if it cannot be read, Pinch uses the window bounds. Transparent interior details stay inside the selection.

The white outline, faint color fringe, HDR glow and glass refraction appear only in the selector. The glass displaces detail without darkening solid colors. The four edges sample the frozen frame for immediate stills. For live selection a temporary ScreenCaptureKit stream excludes Pinch and audio and stops when selection closes. macOS can show its capture indicator during selection. **Reduce Transparency** disables the glass effect. **Reduce Motion** disables transitions.

## Build and release

Run `./build.sh` to create `build/Pinch.app`. Run `./Install.command` from the checkout to build and install. Run `./package.sh` to create a ZIP with the app, compiled shortcut helper, install and restore commands, and a separate SHA-256 checksum in `dist/`.

### Keep the same signing identity for local updates

For a first development build, set `PINCH_SIGN_IDENTITY` to the fingerprint of a valid code signing identity in your login keychain. To pin it across builds, store only the 40-character certificate fingerprint in `~/Library/Application Support/Pinch/SigningIdentity`. The signing key remains in Keychain. With no explicit setting, the build reuses the installed Pinch certificate if available. A fresh build without a configured or installed identity uses ad hoc signing.

Switching from ad hoc signing may require granting screen access again. The installer checks that updates to a certificate-signed app preserve its identity. Use a source build with the same signing identity for subsequent updates. Release packages always use ad hoc signing and exclude local development certificates.

### Releases

The **Build & Release** workflow checks and packages pushes to main and pull requests. To publish, run it manually from main and select **create_release**. The tag defaults to the version from Info.plist. A custom tag, title and prerelease flag are optional.

See [Verification](Verification.md) for local test commands. The compact capture pipeline is adapted from ScreenSnapOverlay.
