import AppKit
import ScreenCaptureKit

@main struct Test {
  @MainActor static func main() async throws {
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
          precondition(halo > 1.1)
        }
        if let output = CommandLine.arguments.dropFirst().first {
          try heic.write(to: URL(fileURLWithPath: output))
        }
      }
    }
    view.kind = 4
    view.hovered = CGRect(x: 10, y: 40, width: 160, height: 250)
    try await Task.sleep(for: .milliseconds(240))
    let rim = view.layer!.sublayers!.first(where: { $0.contentsCenter.width < 1 })!
    let shade = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }.first!
    view.hovered = CGRect(x: 240, y: 80, width: 300, height: 140)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      precondition(shade.animation(forKey: "path") != nil)
      precondition(rim.animation(forKey: "bounds") != nil)
      try await Task.sleep(for: .milliseconds(48))
      let x = rim.presentation()!.position.x
      print("Window transition", 90, x, 390)
      precondition(x > 90 && x < 390)
      view.hovered = CGRect(x: 100, y: 50, width: 200, height: 180)
      let motion = rim.animation(forKey: "position") as! CABasicAnimation
      let start = (motion.fromValue as! NSValue).pointValue.x
      precondition(start >= x && start < 390)
      try await Task.sleep(for: .milliseconds(240))
      precondition(abs(rim.presentation()!.position.x - 200) < 0.1)
    }
    view.kind = 5
    view.selection = NSRect(x: 20, y: 25, width: 24, height: 18)
    precondition(SelectionOutline.radius(view.selection) == 4)
    view.kind = 1
    view.hovered = NSRect(x: 12, y: 20, width: 201, height: 126)
    view.kind = 3
    precondition(view.layer!.sublayers!.first(where: { $0.contentsCenter.width < 1 })!.isHidden)
    window.orderOut(nil)
  }
}
