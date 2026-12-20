import AppKit
import QuartzCore

/// A stretchable, linear-light border. Only the straight sections stretch during a drag.
@MainActor final class SelectionOutline {
  static let padding: CGFloat = 32
  // Linear luminance relative to display white, before display-specific tone mapping.
  private static let peak: Float = 7
  private let shade = CAShapeLayer()
  private let outerGlow = CALayer()
  private let outerGlowFill = CALayer()
  private let outerMask = CAShapeLayer()
  private let exterior = CAShapeLayer()
  private let windowStroke = CALayer()
  private let strokeMask = CAShapeLayer()
  private let windowGlow = CALayer()
  private let glowMask = CAShapeLayer()
  private let glassMask = CAShapeLayer()
  private let rim = CALayer()
  private let shimmer = CALayer()
  let glass = SelectionLens()
  private var lastKey = -1
  private var lastWindowExtended: Bool?
  private static var textures: [Int: CGImage] = [:]
  private static var windowStrokeTextures: [Bool: CGImage] = [:]
  private static var windowGlowTextures: [Bool: CGImage] = [:]

  nonisolated static let maxBevelWidth: CGFloat = 20
  nonisolated static func bevelWidth(_ rect: CGRect) -> CGFloat {
    min(maxBevelWidth, floor(min(rect.width, rect.height) / 4))
  }

  init(in host: CALayer) {
    host.preferredDynamicRange = .high
    shade.fillRule = .evenOdd
    shade.fillColor = NSColor.black.withAlphaComponent(0.5).cgColor
    shade.contentsScale = 2
    host.addSublayer(shade)
    host.addSublayer(glass.layer)
    for layer in [rim, shimmer] {
      layer.contentsScale = 2
      layer.contentsGravity = .resize
      layer.preferredDynamicRange = .high
      layer.minificationFilter = .linear
      layer.magnificationFilter = .linear
      host.addSublayer(layer)
    }
    shimmer.opacity = 0
    // Trace the native silhouette, including asymmetric corners, in the
    // same coordinate system as the shading and the window hit bounds.
    for line in [strokeMask, glowMask, outerMask] {
      line.fillColor = nil
      line.strokeColor = NSColor.white.cgColor
      line.lineJoin = .round
      line.lineCap = .round
      line.contentsScale = 2
    }
    strokeMask.lineWidth = 1.6
    strokeMask.shadowColor = NSColor.white.cgColor
    strokeMask.shadowOpacity = 0.8
    strokeMask.shadowOffset = .zero
    strokeMask.shadowRadius = 2.2
    glowMask.lineWidth = 2.2
    glowMask.shadowColor = NSColor.white.cgColor
    glowMask.shadowOpacity = 1
    glowMask.shadowRadius = 5.5
    glowMask.shadowOffset = .zero
    outerMask.lineWidth = 3.5
    outerMask.shadowColor = NSColor.white.cgColor
    outerMask.shadowOpacity = 0.85
    outerMask.shadowRadius = 9
    outerMask.shadowOffset = .zero
    for layer in [outerGlow, outerGlowFill, windowGlow, windowStroke] {
      layer.contentsScale = 2
      layer.contentsGravity = .resize
      layer.preferredDynamicRange = .high
      layer.minificationFilter = .linear
      layer.magnificationFilter = .linear
    }
    windowStroke.mask = strokeMask
    windowGlow.mask = glowMask
    // Spread the extra light outside the contour without washing out the glass.
    exterior.fillRule = .evenOdd
    exterior.contentsScale = 2
    outerGlow.mask = exterior
    outerGlowFill.mask = outerMask
    outerGlow.addSublayer(outerGlowFill)
    host.addSublayer(outerGlow)
    host.addSublayer(windowGlow)
    host.addSublayer(windowStroke)
  }

  func update(
    _ rect: CGRect, in bounds: CGRect, windowPath: CGPath?, dim: Bool,
    extended: Bool, duration: CFTimeInterval
  ) {
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let time = reduce || windowPath != nil || rim.isHidden || rim.contents == nil ? 0 : duration
    glass.place(in: bounds, rect: rect, duration: time) {
      [weak self] visible in
      self?.paint(visible, in: bounds, windowPath: windowPath,
        dim: dim, extended: extended, reduce: reduce)
    }
  }

  private func paint(
    _ rect: CGRect, in bounds: CGRect, windowPath: CGPath?, dim: Bool, extended: Bool, reduce: Bool
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let path = CGMutablePath()
    path.addRect(bounds)
    outerGlow.isHidden = windowPath == nil
    windowStroke.isHidden = windowPath == nil
    windowGlow.isHidden = windowPath == nil
    if let windowPath {
      path.addPath(windowPath)
      if lastWindowExtended != extended {
        if Self.windowStrokeTextures[extended] == nil {
          Self.windowStrokeTextures[extended] = Self.windowStrokeTexture(extended: extended)
        }
        if Self.windowGlowTextures[extended] == nil {
          Self.windowGlowTextures[extended] = Self.windowGlowTexture(extended: extended)
        }
        let strokeHeadroom: CGFloat = extended ? CGFloat(Self.peak) : 1
        let glowHeadroom: CGFloat = extended ? 2.45 : 1
        windowStroke.contentsHeadroom = strokeHeadroom
        windowStroke.contents = Self.windowStrokeTextures[extended]
        windowGlow.contentsHeadroom = glowHeadroom
        windowGlow.contents = Self.windowGlowTextures[extended]
        outerGlowFill.contentsHeadroom = glowHeadroom
        outerGlowFill.contents = Self.windowGlowTextures[extended]
        lastWindowExtended = extended
      }
      let padded = rect.insetBy(dx: -Self.padding, dy: -Self.padding)
      let localBounds = CGRect(origin: .zero, size: padded.size)
      var paddedTransform = CGAffineTransform(translationX: -padded.minX, y: -padded.minY)
      let localWindowPath = windowPath.copy(using: &paddedTransform) ?? windowPath
      let exteriorPath = CGMutablePath()
      exteriorPath.addRect(localBounds)
      exteriorPath.addPath(localWindowPath)
      outerGlow.frame = padded
      outerGlowFill.frame = localBounds
      exterior.frame = localBounds
      exterior.path = exteriorPath
      outerMask.frame = localBounds
      outerMask.path = localWindowPath
      windowStroke.frame = padded
      strokeMask.frame = localBounds
      strokeMask.path = localWindowPath
      windowGlow.frame = padded
      glowMask.frame = localBounds
      glowMask.path = localWindowPath
      var local = CGAffineTransform(translationX: -rect.minX, y: -rect.minY)
      glassMask.frame = CGRect(origin: .zero, size: rect.size)
      glassMask.path = windowPath.copy(using: &local)
      glass.layer.mask = glassMask
    } else {
      glass.layer.mask = nil
      if !rect.isEmpty { path.addRect(rect) }
    }
    shade.frame = bounds
    shade.isHidden = !dim
    shade.path = path
    rim.isHidden = rect.isEmpty || windowPath != nil
    let animate = !rim.isHidden && !reduce
    shimmer.isHidden = !animate
    if !animate {
      shimmer.removeAnimation(forKey: "wash")
    } else if shimmer.animation(forKey: "wash") == nil {
      let wash = CABasicAnimation(keyPath: "opacity")
      wash.fromValue = 0
      wash.toValue = 0.85
      wash.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      wash.duration = 3.2
      wash.autoreverses = true
      wash.repeatCount = .infinity
      shimmer.add(wash, forKey: "wash")
    }
    guard !rim.isHidden else { return }
    let key = (extended ? 1 : 0) + (animate ? 2 : 0)
    if key != lastKey {
      // Preserve the inner edge of the 90-degree join when stretching a long region.
      let cap = Self.padding + 6
      let side = cap * 2 + 96
      let inset = cap / side
      for layer in [rim, shimmer] where layer === rim || animate {
        let alternate = layer === shimmer
        let cacheKey = key * 2 + (alternate ? 1 : 0)
        if Self.textures[cacheKey] == nil {
          Self.textures[cacheKey] = Self.texture(
            side: side, extended: extended, alternate: alternate)
        }
        layer.contentsCenter = CGRect(
          x: inset, y: inset, width: 1 - inset * 2, height: 1 - inset * 2)
        layer.contentsHeadroom = extended ? CGFloat(Self.peak) : 1
        layer.contents = Self.textures[cacheKey]
      }
      lastKey = key
    }
    rim.frame = rect.insetBy(dx: -Self.padding, dy: -Self.padding)
    shimmer.frame = rim.frame
  }

  private static func texture(side: CGFloat, extended: Bool, alternate: Bool)
    -> CGImage?
  {
    let count = Int(side * 2)
    let half = Float(side) * 0.5
    let inner = half - Float(padding)
    // A neutral white stroke, with a trace of cool and warm light in the falloff.
    let cool = SIMD3<Float>(0.77, 0.91, 1)
    let warm = SIMD3<Float>(1, 0.91, 0.73)
    let lilac = SIMD3<Float>(0.92, 0.83, 1)
    let blush = SIMD3<Float>(1, 0.85, 0.86)
    let topLeft = alternate ? lilac : cool
    let topRight = alternate ? cool : blush
    let bottomLeft = alternate ? blush : warm
    let bottomRight = alternate ? warm : lilac
    let white = SIMD3<Float>(repeating: 1)
    let peak = extended ? Self.peak : 1
    var data = Data(count: count * count * 8)
    data.withUnsafeMutableBytes { bytes in
      let pixels = bytes.bindMemory(to: SIMD4<Float16>.self)
      for row in 0..<count {
        let y = (Float(row) + 0.5) * 0.5 - half
        let dy = abs(y) - inner
        let v = min(1, max(0, 0.5 + y / (2 * inner)))
        let left = topLeft + (bottomLeft - topLeft) * v
        let right = topRight + (bottomRight - topRight) * v
        for col in 0..<count {
          let x = (Float(col) + 0.5) * 0.5 - half
          let dx = abs(x) - inner
          let d = sqrtf(max(dx, 0) * max(dx, 0) + max(dy, 0) * max(dy, 0)) + min(0, max(dx, dy))
          if abs(d) >= Float(padding) { continue }
          let u = min(1, max(0, 0.5 + x / (2 * inner)))
          let tint = left + (right - left) * u
          let core = min(1, max(0, (1.04 - abs(d)) * 2))
          let distance = d > 0 ? d : d * 1.8
          let squared = distance * distance
          let bloom =
            0.35 * expf(-squared / 6) + 0.18 * expf(-squared / 40)
            + 0.055 * expf(-squared / 140)
          let glow = bloom * (d > 0 ? 1 : 0.46) * (1 - core)
          let rgb = white * (peak * core) + tint * (glow * (extended ? 2.45 : 1))
          pixels[row * count + col] = SIMD4(
            Float16(rgb.x), Float16(rgb.y), Float16(rgb.z), Float16(core + glow))
        }
      }
    }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
      .union(.floatComponents).union(.byteOrder16Little)
    guard let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
      let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: count, height: count, bitsPerComponent: 16, bitsPerPixel: 64,
        bytesPerRow: count * 8, space: space, bitmapInfo: info, provider: provider,
        decode: nil, shouldInterpolate: true, intent: .relativeColorimetric)
    else { return nil }
    return CGImageCreateCopyWithContentHeadroom(peak, image) ?? image
  }

  private static func windowStrokeTexture(extended: Bool) -> CGImage? {
    let side = 8
    let peak = extended ? Self.peak : 1
    var data = Data(count: side * side * 8)
    data.withUnsafeMutableBytes { bytes in
      let pixels = bytes.bindMemory(to: SIMD4<Float16>.self)
      let value = SIMD4<Float16>(Float16(peak), Float16(peak), Float16(peak), 1)
      for i in 0..<(side * side) { pixels[i] = value }
    }
    return makeLinearImage(width: side, height: side, data: data, peak: peak)
  }

  private static func windowGlowTexture(extended: Bool) -> CGImage? {
    let side = 32
    let gain: Float = extended ? 2.45 : 1
    let topLeft = SIMD3<Float>(0.77, 0.91, 1)
    let topRight = SIMD3<Float>(1, 0.85, 0.86)
    let bottomLeft = SIMD3<Float>(1, 0.91, 0.73)
    let bottomRight = SIMD3<Float>(0.92, 0.83, 1)
    var data = Data(count: side * side * 8)
    data.withUnsafeMutableBytes { bytes in
      let pixels = bytes.bindMemory(to: SIMD4<Float16>.self)
      let denom = Float(side - 1)
      for row in 0..<side {
        let v = Float(row) / denom
        let left = topLeft + (bottomLeft - topLeft) * v
        let right = topRight + (bottomRight - topRight) * v
        for col in 0..<side {
          let u = Float(col) / denom
          let rgb = (left + (right - left) * u) * gain
          pixels[row * side + col] = SIMD4(Float16(rgb.x), Float16(rgb.y), Float16(rgb.z), 1)
        }
      }
    }
    return makeLinearImage(width: side, height: side, data: data, peak: gain)
  }

  private static func makeLinearImage(width: Int, height: Int, data: Data, peak: Float) -> CGImage? {
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
      .union(.floatComponents).union(.byteOrder16Little)
    guard let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
      let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
        bytesPerRow: width * 8, space: space, bitmapInfo: info, provider: provider,
        decode: nil, shouldInterpolate: true, intent: .relativeColorimetric)
    else { return nil }
    return CGImageCreateCopyWithContentHeadroom(peak, image) ?? image
  }
}
