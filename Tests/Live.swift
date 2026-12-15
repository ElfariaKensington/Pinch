import AVFoundation
import AppKit
import ScreenCaptureKit

@main struct TestRun {
  @MainActor static func main() async {
    do { try await run() } catch {
      print(error)
      exit(1)
    }
  }
  @MainActor static func run() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = NSWindow(
      contentRect: NSScreen.screens[0].frame, styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.backgroundColor = NSColor.systemIndigo
    let text = NSTextField(labelWithString: "Pinch    /    Live capture check     •     01")
    text.font = .systemFont(ofSize: 26, weight: .medium)
    text.textColor = .white
    text.sizeToFit()
    text.setFrameOrigin(CGPoint(x: 80, y: 300))
    window.contentView?.addSubview(text)
    let bar = Toolbar(kind: 5, hdr: true)
    bar.setFrameOrigin(CGPoint(x: 85, y: 40))
    window.contentView?.addSubview(bar)
    window.orderBack(nil)
    try await Task.sleep(for: .milliseconds(300))
    let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let w = list.windows.first(where: { $0.windowID == window.windowNumber }) else {
      throw Problem("Window missing")
    }
    let target = Target(window: w, scale: window.backingScaleFactor)
    print("Window pixels", target.pixels)
    let settings = UserDefaults.standard
    for (hdr, full) in [(false, false), (true, false), (false, true), (true, true)] {
      settings.set(full, forKey: "fullQuality")
      settings.set(true, forKey: "compact1080")
      let image = try await target.image(pointer: false, hdr: hdr, shadow: false)
      let url = URL(
        fileURLWithPath: (full ? "native-" : "compact-") + (hdr ? "hdr.mp4" : "sdr.mp4"))
      let formats: [StillFormat] = hdr ? [.heic] : [.png, .heic, .jpeg]
      for format in formats {
        let data = try format.encode(image, hdr: hdr)
        try data.write(to: url.deletingPathExtension().appendingPathExtension(format.ext))
        print(hdr, format.name, data.count)
      }
      let recorder = try RecordingSession(destination: url)
      guard
        try await recorder.start(
          screen: window.screen!, region: nil, windowID: w.windowID,
          hdr: hdr, audio: false, mic: nil, clicks: false)
      else {
        throw Problem("Could not start the reference engine")
      }
      for i in 0..<50 {
        try await Task.sleep(for: .milliseconds(16))
        text.stringValue = "Pinch    /    Live capture check     •     \(i)"
        text.setFrameOrigin(CGPoint(x: 80 + i * 4, y: 300))
      }
      try await Task.sleep(for: .milliseconds(400))
      guard try await recorder.stop() != nil, FileManager.default.fileExists(atPath: url.path)
      else {
        throw Problem("The reference engine did not return a finished file")
      }
      let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first!
      let size = try await track.load(.naturalSize)
      let codec = try await track.load(.formatDescriptions).first!.mediaSubType
      print(url.lastPathComponent, size, codec)
      precondition(codec == (full || hdr ? .hevc : .h264))
      if full {
        let scale = window.backingScaleFactor
        let pixels = CGSize(
          width: floor(w.frame.width * scale / 2) * 2, height: floor(w.frame.height * scale / 2) * 2
        )
        precondition(size == pixels)
      } else {
        precondition(size.height <= 1080)
      }
    }
    window.orderOut(nil)
  }
}
