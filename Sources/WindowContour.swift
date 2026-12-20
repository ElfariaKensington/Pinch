import AppKit
import ScreenCaptureKit

// Unit coordinates, AppKit origin. Keep only the outline for this picker
// session. Interior transparency (glass, toolbars) must not create holes.
struct WindowContour {
  let path: CGPath

  func placed(in rect: CGRect) -> CGPath {
    var transform = CGAffineTransform(
      a: rect.width, b: 0, c: 0, d: rect.height,
      tx: rect.minX, ty: rect.minY)
    return path.copy(using: &transform) ?? CGPath(rect: rect, transform: nil)
  }

  static func measure(id: CGWindowID) async throws -> WindowContour? {
    let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    guard let window = list.windows.first(where: { $0.windowID == id }) else { return nil }
    return try await measure(window: window)
  }

  static func measure(window: SCWindow) async throws -> WindowContour? {
    try Task.checkCancellation()
    let config = SCScreenshotConfiguration()
    config.includeChildWindows = false
    config.ignoreShadows = true
    config.showsCursor = false
    config.dynamicRange = .sdr
    let longest = max(window.frame.width, window.frame.height)
    if longest > 1 {
      let scale = min(1, 1024 / longest)
      config.width = max(2, Int((window.frame.width * scale).rounded()))
      config.height = max(2, Int((window.frame.height * scale).rounded()))
    }
    let output = try await SCScreenshotManager.captureScreenshot(
      contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
    try Task.checkCancellation()
    guard let standard = output.sdrImage else { return nil }
    return trace(standard)
  }

  // Sample the alpha channel without assuming a specific byte order or
  // pixel format. Each scanline contributes its left and right outer edge.
  static func trace(_ image: CGImage) -> WindowContour? {
    let w = image.width
    let h = image.height
    guard w > 1, h > 1,
      let buffer = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
      let data = buffer.data?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    buffer.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var left: [CGPoint] = []
    var right: [CGPoint] = []
    let width = CGFloat(w)
    let height = CGFloat(h)
    for row in 0..<h {
      let pixels = data.advanced(by: row * buffer.bytesPerRow)
      var low = 0
      while low < w && pixels[low] < 32 { low += 1 }
      if low == w { continue }
      var high = w - 1
      while high > low && pixels[high] < 32 { high -= 1 }
      let y = 1 - (CGFloat(row) + 0.5) / height
      let x0 = (CGFloat(low + 1) - CGFloat(pixels[low]) / 255) / width
      let x1 = (CGFloat(high) + CGFloat(pixels[high]) / 255) / width
      append(CGPoint(x: x0, y: y), to: &left)
      append(CGPoint(x: x1, y: y), to: &right)
    }
    guard left.count >= 2 else { return nil }
    for index in [0, left.count - 1] {
      left[index].y += (index == 0 ? 0.5 : -0.5) / height
    }
    for index in [0, right.count - 1] {
      right[index].y += (index == 0 ? 0.5 : -0.5) / height
    }
    let path = CGMutablePath()
    path.addLines(between: left + right.reversed())
    path.closeSubpath()
    return WindowContour(path: path)
  }

  private static func append(_ point: CGPoint, to edge: inout [CGPoint]) {
    let n = edge.count
    if n >= 2 && edge[n - 2].x == point.x && edge[n - 1].x == point.x {
      edge[n - 1] = point
    } else {
      edge.append(point)
    }
  }
}
