import AppKit
import ScreenCaptureKit

@main struct Test {
  // Use synthetic pixels so edge order and orientation are deterministic on
  // both standard and Retina displays, regardless of the desktop behind Pinch.
  static func checkGlass(scale: CGFloat) async throws {
    let canvas = CGRect(x: 0, y: 0, width: 320, height: 240)
    let size = CGSize(width: canvas.width * scale, height: canvas.height * scale)
    let renderer = try LensRenderer(size: size, scale: scale)!
    var input: CVPixelBuffer?
    let attributes: [CFString: Any] = [
      kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
      kCVPixelBufferMetalCompatibilityKey: true,
    ]
    let status = CVPixelBufferCreate(
      nil, Int(size.width), Int(size.height),
      kCVPixelFormatType_32BGRA, attributes as CFDictionary, &input)
    precondition(status == kCVReturnSuccess)
    let source = input!
    CVPixelBufferLockBaseAddress(source, [])
    for y in 0..<Int(size.height) {
      let row = CVPixelBufferGetBaseAddress(source)!.advanced(
        by: y * CVPixelBufferGetBytesPerRow(source)
      )
      .assumingMemoryBound(to: UInt32.self)
      for x in 0..<Int(size.width) {
        if y < Int(80 * scale) {
          row[x] = 0xffff_0000
        } else if y >= Int(150 * scale) {
          row[x] = 0xff00_00ff
        } else {
          row[x] = x < Int(size.width / 2) ? 0xff00_ff00 : 0xffff_ff00
        }
      }
    }
    CVPixelBufferUnlockBaseAddress(source, [])
    for box in [
      CGRect(x: 20, y: 30, width: 269, height: 191),
      CGRect(x: 0, y: 0, width: 16, height: 17), canvas,
    ] {
      let layout = LensLayout(box, in: canvas, scale: scale)
      precondition(layout.rect == box)
      let result = await withCheckedContinuation { continuation in
        renderer.render(.init(pixels: source), layout: layout) {
          continuation.resume(returning: $0)
        }
      }
      let atlas = result!.pixels
      CVPixelBufferLockBaseAddress(atlas, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(atlas, .readOnly) }
      let depth = Int(layout.depth)
      let corner = CVPixelBufferGetBaseAddress(atlas)!.load(as: UInt32.self)
      precondition(corner >> 24 > 0 && corner >> 24 < 32)
      let expected: [UInt32] = [0xff0000, 0x0000ff, 0x00ff00, 0xffff00]
      for (i, strip) in layout.strips.enumerated() {
        let x = Int(i < 2 ? strip.midX : strip.height / 2)
        func pixel(_ y: Int) -> UInt32 {
          let offset = (depth * i + y) * CVPixelBufferGetBytesPerRow(atlas) + x * 4
          return CVPixelBufferGetBaseAddress(atlas)!.load(fromByteOffset: offset, as: UInt32.self)
        }
        let edge = pixel(i.isMultiple(of: 2) ? 0 : depth - 1)
        let inside = pixel(i.isMultiple(of: 2) ? depth - 1 : 0)
        // Flat input leaves the background intact, with only a white glint.
        precondition(edge >> 24 > 0 && edge >> 24 < 32 && inside >> 24 < 5)
        for channel in [0, 8, 16] {
          let base = Int(expected[i] >> channel & 255)
          let premultiplied = Int(edge >> channel & 255)
          let output = premultiplied + base * (255 - Int(edge >> 24)) / 255
          precondition(output >= base, "Flat edges must not darken")
        }
      }
    }
    // Slide every edge over one high-contrast boundary. A reversed sample
    // path duplicates the boundary, just as it duplicates strokes of text.
    CVPixelBufferLockBaseAddress(source, [])
    let inset = Int(48 * scale)
    for y in 0..<Int(size.height) {
      let row = CVPixelBufferGetBaseAddress(source)!.advanced(
        by: y * CVPixelBufferGetBytesPerRow(source)
      ).assumingMemoryBound(to: UInt32.self)
      for x in 0..<Int(size.width) {
        let distance = min(x, y, Int(size.width) - 1 - x, Int(size.height) - 1 - y)
        row[x] = distance < inset ? 0xff00_0000 : 0xffff_ffff
      }
    }
    CVPixelBufferUnlockBaseAddress(source, [])
    var reversals = 0
    var refractions = 0
    for offset in 0...44 {
      let margin = CGFloat(48 - offset)
      let box = canvas.insetBy(dx: margin, dy: margin)
      let layout = LensLayout(box, in: canvas, scale: scale)
      let result = await withCheckedContinuation { continuation in
        renderer.render(.init(pixels: source), layout: layout) {
          continuation.resume(returning: $0)
        }
      }
      let atlas = result!.pixels
      CVPixelBufferLockBaseAddress(atlas, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(atlas, .readOnly) }
      let depth = Int(layout.depth)
      for (i, strip) in layout.strips.enumerated() {
        let x = Int(i < 2 ? strip.midX : strip.height / 2)
        var previous = 0
        for step in 0...depth {
          let background = step < Int(CGFloat(offset) * scale) ? 0 : 255
          var brightness = background
          if step < depth {
            let y = i * depth + (i.isMultiple(of: 2) ? step : depth - 1 - step)
            let index = y * CVPixelBufferGetBytesPerRow(atlas) + x * 4
            let pixel = CVPixelBufferGetBaseAddress(atlas)!.load(
              fromByteOffset: index, as: UInt32.self)
            brightness = Int(pixel >> 8 & 255) + background * (255 - Int(pixel >> 24)) / 255
          }
          if background == 0 && brightness > 190 { refractions += 1 }
          if previous > 127 && brightness <= 127 { reversals += 1 }
          previous = brightness
        }
      }
    }
    print("Reversed boundaries at scale", scale, reversals)
    precondition(reversals == 0)
    precondition(refractions > 0, "Refraction must still bend the test pattern")
    print("Verified non-darkening glass at scale", scale, "displaced samples", refractions)
  }

  @MainActor static func main() async throws {
    try await checkGlass(scale: 1)
    try await checkGlass(scale: 2)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let rect = CGRect(x: 0, y: 0, width: 560, height: 360)
    let window = NSWindow(
      contentRect: rect.offsetBy(dx: 100, dy: 190), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.backgroundColor = .clear
    window.isOpaque = false
    let content = NSView(frame: rect)
    content.wantsLayer = true
    window.contentView = content
    let bg = CAGradientLayer()
    bg.frame = rect
    bg.colors = [NSColor(white: 0.12, alpha: 1).cgColor, NSColor(white: 0.94, alpha: 1).cgColor]
    bg.startPoint = .init(x: 0.1, y: 0)
    bg.endPoint = .init(x: 0.95, y: 1)
    content.layer!.addSublayer(bg)
    let view = SelectionView(frame: rect)
    content.addSubview(view)
    view.kind = 5
    view.selection = NSRect(x: 60, y: 52, width: 440, height: 256)
    precondition(view.layer!.sublayers!.allSatisfy { $0.cornerRadius != 3.25 })
    precondition(SelectionOutline.bevelWidth(view.selection) == 20)
    let edge = view.layer!.sublayers!.first(where: { $0.contentsCenter.width < 1 })!
    if (window.screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1 {
      precondition(edge.contentsHeadroom == 7)
    }
    let dimmer = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }.first!
    precondition(dimmer.fillColor?.alpha == 0.5)
    func isDimmed(_ p: CGPoint) -> Bool { dimmer.path!.contains(p, using: .evenOdd) }
    for x in [view.selection.minX + 1, view.selection.maxX - 1] {
      for y in [view.selection.minY + 1, view.selection.maxY - 1] {
        precondition(!isDimmed(CGPoint(x: x, y: y)), "Free selection corner was rounded")
      }
    }
    precondition(isDimmed(CGPoint(x: view.selection.minX - 1, y: view.selection.minY + 1)))
    window.orderBack(nil)
    try await Task.sleep(for: .milliseconds(450))
    let stock = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    let w = stock.windows.first { $0.windowID == window.windowNumber }!
    for hdr in [false, true] {
      let filter = SCContentFilter(desktopIndependentWindow: w)
      let conf =
        hdr
        ? SCStreamConfiguration(preset: .captureHDRScreenshotCanonicalDisplay)
        : SCStreamConfiguration()
      conf.width = 1120
      conf.height = 720
      conf.showsCursor = false
      conf.ignoreShadowsSingleWindow = true
      let img = try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: conf)
      let layer = view.layer!.sublayers!.first(where: { $0.contentsCenter.width < 1 })!
      precondition(layer.contents != nil)
      print(
        "HDR", hdr, "input headroom", layer.contentsHeadroom, "captured headroom",
        img.contentHeadroom)
      precondition(abs(layer.frame.minX + SelectionOutline.padding - view.selection.minX) < 0.1)
      precondition(abs(layer.frame.maxY - SelectionOutline.padding - view.selection.maxY) < 0.1)
      var data = [Float](repeating: 0, count: img.width * img.height * 4)
      data.withUnsafeMutableBytes { bytes in
        let ctx = CGContext(
          data: bytes.baseAddress, width: img.width, height: img.height, bitsPerComponent: 32,
          bytesPerRow: img.width * 16,
          space: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(img, in: .init(x: 0, y: 0, width: img.width, height: img.height))
      }
      let peak = data.max()!
      print("peak", peak)
      if hdr {
        let x = Int(view.selection.minX * 2)
        let index = (img.height / 2 * img.width + x) * 4
        let core = data[index...index + 2]
        print("White stroke", Array(core))
        precondition(core.min()! > 0.96 * core.max()!)
      }
      if hdr && (window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1) > 1.5 {
        precondition(peak > 1.1)
        let heic = try StillFormat.heic.encode(img, hdr: true)
        let decoded = CIImage(data: heic, options: [.expandToHDR: true])!
        print("HEIC headroom", decoded.contentHeadroom)
        precondition(decoded.contentHeadroom > 1.1)
        if (window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1) >= 7 {
          precondition(peak > 6.5)
          let x = Int(view.selection.minX * 2) - 8
          let index = (img.height / 3 * img.width + x) * 4
          let halo = data[index...index + 2].max()!
          print("Outer glow at four points", halo)
          precondition(halo > 0.1 && halo < 1.1)
        }
        if let output = CommandLine.arguments.dropFirst().first {
          try heic.write(to: URL(fileURLWithPath: output))
        }
      }
    }
    view.kind = 4
    // Source alpha has curved bottom corners and square top corners.
    let shape = CGContext(data: nil, width: 160, height: 250, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    shape.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 160, height: 250),
      cornerWidth: 35, cornerHeight: 35, transform: nil))
    shape.fillPath()
    shape.fill(CGRect(x: 0, y: 125, width: 160, height: 125))
    let contour = WindowContour.trace(shape.makeImage()!)!
    view.setWindow(CGRect(x: 10, y: 40, width: 160, height: 250), contour: contour)
    try await Task.sleep(for: .milliseconds(240))
    precondition(isDimmed(CGPoint(x: 11, y: 41)), "Bottom corner must follow source alpha")
    precondition(!isDimmed(CGPoint(x: 11, y: 289)), "Top corner must remain square")
    precondition(isDimmed(CGPoint(x: 18, y: 48)), "Native outline is deeper than a 20 pt arc")
    let windowStroke = view.layer!.sublayers!.last(where: { $0.mask is CAShapeLayer && $0 !== view.glass?.layer })!
    let strokeMask = windowStroke.mask as! CAShapeLayer
    let shade = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }.first!
    view.hovered = CGRect(x: 240, y: 80, width: 300, height: 140)
    func checkAlignment() {
      let box = view.glass!.layer.frame
      precondition(box == view.hovered, "Highlight must snap to the actual window")
      let maskBox = strokeMask.path!.boundingBoxOfPath.offsetBy(
        dx: windowStroke.frame.minX, dy: windowStroke.frame.minY)
      precondition(maskBox == box && !windowStroke.isHidden)
      precondition(!shade.path!.contains(CGPoint(x: box.midX, y: box.midY), using: .evenOdd))
      precondition(shade.path!.contains(CGPoint(x: box.minX - 1, y: box.midY), using: .evenOdd))
    }
    try await Task.sleep(for: .milliseconds(55))
    checkAlignment()
    if (window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1) >= 7 {
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
      if let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) {
        let cfg = SCScreenshotConfiguration()
        cfg.displayIntent = .canonical
        cfg.dynamicRange = .bothSDRAndHDR
        cfg.ignoreShadows = true
        let out = try await SCScreenshotManager.captureScreenshot(
          contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: cfg)
        let hdrImg = out.hdrImage!
        var wdata = [Float](repeating: 0, count: hdrImg.width * hdrImg.height * 4)
        wdata.withUnsafeMutableBytes { bytes in
          let ctx = CGContext(
            data: bytes.baseAddress, width: hdrImg.width, height: hdrImg.height, bitsPerComponent: 32,
            bytesPerRow: hdrImg.width * 16,
            space: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
          ctx.draw(hdrImg, in: .init(x: 0, y: 0, width: hdrImg.width, height: hdrImg.height))
        }
        let wpeak = wdata.max()!
        print("Window selector HDR headroom", hdrImg.contentHeadroom, "peak", wpeak)
        precondition(wpeak > 6.5, "Window selector outline must render in HDR")
      }
    }
    for i in 0..<12 {
      view.hovered = CGRect(x: i % 2 == 0 ? 100 : 240, y: 50, width: 200, height: 180)
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: .milliseconds(70))
    checkAlignment()
    try await Task.sleep(for: .milliseconds(200))
    checkAlignment()
    print("Window changes snap to the final bounds and remain aligned.")
    view.kind = 5
    view.selection = NSRect(x: 20, y: 25, width: 24, height: 18)
    precondition(SelectionOutline.bevelWidth(view.selection) == 4)
    view.kind = 1
    view.hovered = NSRect(x: 12, y: 20, width: 201, height: 126)
    view.kind = 3
    precondition(view.layer!.sublayers!.first(where: { $0.contentsCenter.width < 1 })!.isHidden)
    window.orderOut(nil)
  }
}
