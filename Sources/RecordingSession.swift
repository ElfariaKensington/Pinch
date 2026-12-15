import AVFoundation
import AppKit
import ScreenCaptureKit

// Pin the exact validated snapshot for the upstream engine's content query.
// If a selected window disappears during the countdown, never fall back to the desktop.
// All actual content filters, stream configuration and writing belong to CaptureEngine.
struct SCShareableContent: @unchecked Sendable {
  @TaskLocal static var selection: SCShareableContent?
  let snapshot: ScreenCaptureKit.SCShareableContent
  var windows: [SCWindow] { snapshot.windows }
  var displays: [SCDisplay] { snapshot.displays }
  var applications: [SCRunningApplication] { snapshot.applications }

  static func excludingDesktopWindows(_ exclude: Bool, onScreenWindowsOnly: Bool) async throws
    -> SCShareableContent
  {
    guard let selection, !exclude, onScreenWindowsOnly else {
      throw Problem("No active selection.")
    }
    return selection
  }
}

// CaptureEngine calls this hook only after a successful finishWriting.
@MainActor enum FloatingThumbnailController {
  struct Result {
    let url: URL
    let preview: NSImage?
    let screen: NSScreen
  }
  @TaskLocal static var session: RecordingSession?
  static func show(fileURL: URL, previewImage: NSImage?, on screen: NSScreen) {
    session?.result = Result(url: fileURL, preview: previewImage, screen: screen)
  }
}

@MainActor final class RecordingSession {
  private let engine = CaptureEngine()
  let destination: URL
  private let staging: URL
  fileprivate var result: FloatingThumbnailController.Result?

  init(destination: URL) throws {
    self.destination = destination
    // Upstream replaces a same-second filename. Give each run its own directory.
    staging = destination.deletingLastPathComponent().appendingPathComponent(
      ".pinch-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
  }

  private func removeEmptyDirectory() {
    // rmdir only succeeds for an empty directory. Never discard a partial movie.
    _ = staging.withUnsafeFileSystemRepresentation { rmdir($0!) }
  }

  func start(
    screen: NSScreen, region: CGRect?, windowID: CGWindowID?, hdr: Bool,
    audio: Bool, mic: String?, clicks: Bool
  ) async throws -> Bool {
    defer { if !engine.isRecording { removeEmptyDirectory() } }
    let snapshot = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
      .uint32Value
    guard snapshot.displays.contains(where: { $0.displayID == id }) else {
      throw Problem("The display was disconnected.")
    }
    if let windowID, !snapshot.windows.contains(where: { $0.windowID == windowID }) {
      throw Problem("The selected window is no longer available.")
    }
    var device = mic
    if mic == "" {
      guard let input = AVCaptureDevice.default(for: .audio) else {
        throw Problem("No default microphone is available.")
      }
      device = input.uniqueID
    }
    let mode: CaptureMode =
      windowID != nil ? .recordWindow : region != nil ? .recordRegion : .recordScreen
    await SCShareableContent.$selection.withValue(.init(snapshot: snapshot)) {
      await engine.startRecording(
        mode: mode, screen: screen, region: region, windowID: windowID, format: hdr ? .hdr : .sdr,
        includeSystemAudio: audio, microphoneID: device, showMouseClicks: clicks,
        outputDirectory: staging, destination: .other, showFloatingThumbnail: true, onStopped: {})
    }
    return engine.isRecording
  }

  func stop() async throws -> FloatingThumbnailController.Result? {
    await FloatingThumbnailController.$session.withValue(self) {
      await engine.stopRecording()
    }
    defer { removeEmptyDirectory() }
    guard let result else { return nil }
    do {
      try FileManager.default.moveItem(at: result.url, to: destination)
    } catch {
      NSWorkspace.shared.activateFileViewerSelecting([result.url])
      throw Problem(
        "The finished recording remains at \(result.url.path). " + error.localizedDescription)
    }
    return result
  }
}
