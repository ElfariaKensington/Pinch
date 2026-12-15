import AppKit

let iconset = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = size * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    let factor = CGFloat(side) / 1024
    ctx.scaleBy(x: factor, y: factor)
    let body = NSBezierPath(
      roundedRect: CGRect(x: 84, y: 84, width: 856, height: 856), xRadius: 204, yRadius: 204)
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -15 * factor), blur: 28 * factor,
      color: NSColor.black.withAlphaComponent(0.30).cgColor)
    NSColor.systemBlue.setFill()
    body.fill()
    ctx.restoreGState()
    NSGradient(colors: [
      NSColor(srgbRed: 0.06, green: 0.19, blue: 0.64, alpha: 1),
      NSColor(srgbRed: 0.12, green: 0.54, blue: 0.98, alpha: 1),
      NSColor(srgbRed: 0.29, green: 0.86, blue: 1, alpha: 1),
    ])!.draw(in: body, angle: 65)
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -9 * factor), blur: 18 * factor,
      color: NSColor.black.withAlphaComponent(0.24).cgColor)
    let corners = NSBezierPath()
    for x: CGFloat in [-1, 1] {
      for y: CGFloat in [-1, 1] {
        func point(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
          CGPoint(x: 512 + a * x, y: 512 + b * y)
        }
        corners.move(to: point(104, 206))
        corners.line(to: point(194, 206))
        corners.curve(
          to: point(262, 138), controlPoint1: point(235, 206), controlPoint2: point(262, 179))
        corners.line(to: point(262, 58))
      }
    }
    corners.lineWidth = 52
    corners.lineCapStyle = .round
    NSColor.white.setStroke()
    corners.stroke()
    let circle = NSBezierPath(ovalIn: CGRect(x: 379, y: 379, width: 266, height: 266))
    NSColor.white.setFill()
    circle.fill()
    ctx.restoreGState()
    NSGradient(starting: NSColor.systemRed, ending: NSColor.systemOrange)!.draw(
      in: NSBezierPath(ovalIn: CGRect(x: 408, y: 408, width: 208, height: 208)), angle: 65)
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 2 ? "@2x" : ""
    try rep.representation(using: .png, properties: [:])!.write(
      to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
  }
}
