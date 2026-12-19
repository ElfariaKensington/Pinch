import AVFoundation
import AVKit
import AppKit
import CoreImage
import ScreenCaptureKit

@main struct TestRun {
  @MainActor static func main() async {
    do { try await run() } catch {
      print(error)
      exit(1)
    }
  }
  // Render known linear levels across the middle of a real window. Metadata
  // alone cannot distinguish clipped SDR content from an HDR recording.
  @MainActor static func addHighlights(to view: NSView) {
    let pixels = [Float16(1), 2, 3, 5].map { SIMD4<Float16>($0, $0, $0, 1) }
    let data = pixels.withUnsafeBytes { Data($0) }
    let image = CGImage(
      width: pixels.count, height: 1, bitsPerComponent: 16, bitsPerPixel: 64,
      bytesPerRow: data.count, space: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        .union(.floatComponents).union(.byteOrder16Little),
      provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false,
      intent: .relativeColorimetric)!
    let strip = CALayer()
    strip.frame = CGRect(x: 0, y: view.bounds.midY - 48, width: view.bounds.width, height: 96)
    strip.preferredDynamicRange = .high
    strip.magnificationFilter = .nearest
    strip.contents = CGImageCreateCopyWithContentHeadroom(5, image)
    strip.contentsHeadroom = 5
    view.wantsLayer = true
    view.layer!.preferredDynamicRange = .high
    view.layer!.addSublayer(strip)
  }

  static func checkStill(_ data: Data, standard: CGImage, extended: CGImage) throws {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let base = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR] as CFDictionary),
      let hdr = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary)
    else { throw Problem("Could not decode both HEIC representations") }
    let context = CIContext()
    func level(_ image: CGImage, _ column: Int) -> Float {
      let box = CGRect(x: image.width * column / 8, y: image.height / 2, width: 1, height: 1)
      var pixel = SIMD4<Float>.zero
      context.render(CIImage(cgImage: image), toBitmap: &pixel, rowBytes: 16, bounds: box,
        format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
      return pixel.x
    }
    let white = level(base, 1)
    let peak = level(hdr, 7)
    print("HEIC base white and extended peak", white, peak)
    precondition(abs(white - level(standard, 1)) < 0.08)
    precondition(abs(peak - level(extended, 7)) < 0.35)
  }

  static func checkHighlights(_ url: URL, headroom: CGFloat) async throws {
    let asset = AVURLAsset(url: url)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let description = try await track.load(.formatDescriptions)[0]
    let transfer = CMFormatDescriptionGetExtension(
      description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
    precondition(transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ)
    let primaries = CMFormatDescriptionGetExtension(
      description, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
    let matrix = CMFormatDescriptionGetExtension(
      description, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String
    precondition(primaries == AVVideoColorPrimaries_ITU_R_2020)
    precondition(matrix == AVVideoYCbCrMatrix_ITU_R_2020)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    ])
    reader.add(output)
    guard reader.startReading(), let frame = output.copyNextSampleBuffer(),
      let pixel = CMSampleBufferGetImageBuffer(frame)
    else { throw Problem("Could not decode the HDR recording") }
    defer { reader.cancelReading() }
    CVPixelBufferLockBaseAddress(pixel, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
    let w = CVPixelBufferGetWidthOfPlane(pixel, 0)
    let h = CVPixelBufferGetHeightOfPlane(pixel, 0)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0)
    let row = CVPixelBufferGetBaseAddressOfPlane(pixel, 0)!.advanced(by: (h / 2) * stride)
      .assumingMemoryBound(to: UInt16.self)
    // P010 stores each 10-bit sample in the high bits of a 16-bit word.
    let values = (0..<4).map { index -> Int in
      let x = (2 * index + 1) * w / 8
      let samples = (-16...16).map { Int(row[x + $0] >> 6) }
      return samples.sorted()[16]
    }
    print(url.lastPathComponent, "decoded 1x, 2x, 3x and 5x luma", values)
    precondition((550...595).contains(values[0]))
    if headroom >= 2 { precondition(values[1] > values[0] + 35) }
    if headroom >= 3 { precondition(values[2] > values[1] + 15) }
    if headroom >= 5 { precondition(values[3] > values[2] + 15) }
  }

  @MainActor static func checkPlayback(_ url: URL) async throws {
    guard AVPlayer.eligibleForHDRPlayback else { return }
    let box = CGRect(x: 80, y: 80, width: 640, height: 400)
    let window = NSWindow(
      contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
    let view = AVPlayerView(frame: CGRect(origin: .zero, size: box.size))
    view.preferredDisplayDynamicRange = .high
    view.controlsStyle = .none
    view.videoGravity = .resize
    let player = AVPlayer(url: url)
    view.player = player
    window.contentView = view
    window.orderBack(nil)
    defer {
      player.pause()
      window.orderOut(nil)
    }
    player.play()
    for _ in 0..<80 {
      if view.isReadyForDisplay { break }
      try await Task.sleep(for: .milliseconds(40))
    }
    guard view.isReadyForDisplay else { throw Problem("No HDR frame for playback") }
    try await Task.sleep(for: .milliseconds(300))
    let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let item = list.windows.first(where: { $0.windowID == window.windowNumber }) else {
      throw Problem("Playback window missing")
    }
    let image = try await StillCapture.available().expose(
      windowID: item.windowID, options: .init(hdr: true, pointer: false, shadow: false)).image(hdr: true)
    let context = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 32,
      bytesPerRow: image.width * 16, space: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = context.data!.assumingMemoryBound(to: Float.self)
    let row = (image.height / 2) * image.width
    let levels = (0..<4).map { index -> Float in
      let x = (index * 2 + 1) * image.width / 8
      return data[4 * (row + x)]
    }
    print(url.lastPathComponent, "linear playback", levels)
    if (window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1) >= 5 {
      precondition(levels[0] > 0.5 && levels[3] > levels[0] * 2)
      precondition(zip(levels, levels.dropFirst()).allSatisfy { $0 < $1 })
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
    addHighlights(to: window.contentView!)
    window.orderBack(nil)
    try await Task.sleep(for: .milliseconds(300))
    let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let w = list.windows.first(where: { $0.windowID == window.windowNumber }) else {
      throw Problem("Window missing")
    }
    let target = try await StillCapture.available()
    let settings = UserDefaults.standard
    for (hdr, full) in [(false, false), (true, false), (false, true), (true, true)] {
      settings.set(full, forKey: "fullQuality")
      settings.set(true, forKey: "compact1080")
      let exposure = try await target.expose(
        windowID: w.windowID, options: .init(hdr: hdr, pointer: false, shadow: false))
      let image = exposure.image(hdr: hdr)
      precondition(image.width == Int(window.frame.width * window.backingScaleFactor))
      let url = URL(
        fileURLWithPath: (full ? "native-" : "compact-") + (hdr ? "hdr.mp4" : "sdr.mp4"))
      let formats: [StillFormat] = hdr ? [.heic] : [.png, .heic, .jpeg]
      for format in formats {
        let data = try format.encode(image, hdr: hdr, sdrBase: exposure.standard)
        if hdr && image.contentHeadroom > 1 {
          try checkStill(data, standard: exposure.standard, extended: image)
        }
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
      if hdr {
        try await checkHighlights(
          url, headroom: window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        try await checkPlayback(url)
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
