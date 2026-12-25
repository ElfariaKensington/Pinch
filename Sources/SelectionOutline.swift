import AppKit
import QuartzCore

/// A stretchable, linear-light border. Only the straight sections stretch during a drag.
@MainActor final class SelectionOutline {
  static let padding: CGFloat = 32
  // Linear luminance relative to display white, before display-specific tone mapping.
  nonisolated private static let peak: Float = 7
  private let shade = CAShapeLayer()
  private let outerGlow = CALayer()
  private let windowStroke = CALayer()
  private let strokeMask = CAShapeLayer()
  private let glassMask = CAShapeLayer()
  private let rim = CALayer()
  private let shimmer = CALayer()
  let glass = SelectionLens()
  private var lastKey = -1
  private var lastWindowExtended: Bool?
  private struct GlowKey: Hashable {
    let shapeID: ObjectIdentifier?
    let width: Int
    let height: Int
    let extended: Bool
  }
  private var lastGlowKey: GlowKey?
  private var glowCache: [GlowKey: CGImage] = [:]
  private var glowTask: Task<Void, Never>?
  private static var textures: [Int: CGImage] = [:]
  private static var windowStrokeTextures: [Bool: CGImage] = [:]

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
    // Keep the crisp white HDR core as a vector CAShapeLayer mask (zero blur).
    // The soft inner/outer Gaussian glows are pre-rendered once per contour
    // size into a single low-frequency HDR image so switching windows never
    // triggers dynamic shadowRadius offscreen blurs or nested mask buffers.
    strokeMask.fillColor = nil
    strokeMask.strokeColor = NSColor.white.cgColor
    strokeMask.lineWidth = 1.6
    strokeMask.lineJoin = .round
    strokeMask.lineCap = .round
    strokeMask.contentsScale = 2
    for layer in [outerGlow, windowStroke] {
      layer.contentsScale = 2
      layer.contentsGravity = .resize
      layer.preferredDynamicRange = .high
      layer.minificationFilter = .linear
      layer.magnificationFilter = .linear
    }
    windowStroke.mask = strokeMask
    host.addSublayer(outerGlow)
    host.addSublayer(windowStroke)
  }

  func update(
    _ rect: CGRect, in bounds: CGRect, windowPath: CGPath?, windowShapeID: ObjectIdentifier? = nil,
    dim: Bool, extended: Bool, duration: CFTimeInterval, keepLensStream: Bool = false
  ) {
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let time = reduce || windowPath != nil || rim.isHidden || rim.contents == nil ? 0 : duration
    glass.place(in: bounds, rect: rect, duration: time, keepStream: keepLensStream) {
      [weak self] visible in
      self?.paint(visible, in: bounds, windowPath: windowPath, windowShapeID: windowShapeID,
        dim: dim, extended: extended, reduce: reduce)
    }
  }

  private func paint(
    _ rect: CGRect, in bounds: CGRect, windowPath: CGPath?, windowShapeID: ObjectIdentifier?,
    dim: Bool, extended: Bool, reduce: Bool
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let path = CGMutablePath()
    path.addRect(bounds)
    outerGlow.isHidden = windowPath == nil
    windowStroke.isHidden = windowPath == nil
    if let windowPath {
      path.addPath(windowPath)
      if lastWindowExtended != extended {
        if Self.windowStrokeTextures[extended] == nil {
          Self.windowStrokeTextures[extended] = Self.windowStrokeTexture(extended: extended)
        }
        let strokeHeadroom: CGFloat = extended ? CGFloat(Self.peak) : 1
        windowStroke.contentsHeadroom = strokeHeadroom
        windowStroke.contents = Self.windowStrokeTextures[extended]
        lastWindowExtended = extended
      }
      let padded = rect.insetBy(dx: -Self.padding, dy: -Self.padding)
      let localBounds = CGRect(origin: .zero, size: padded.size)
      var paddedTransform = CGAffineTransform(translationX: -padded.minX, y: -padded.minY)
      let localWindowPath = windowPath.copy(using: &paddedTransform) ?? windowPath
      outerGlow.frame = padded
      let glowKey = GlowKey(
        shapeID: windowShapeID,
        width: Int(padded.width.rounded()),
        height: Int(padded.height.rounded()),
        extended: extended)
      if glowKey != lastGlowKey {
        lastGlowKey = glowKey
        glowTask?.cancel()
        glowTask = nil
        if let cached = glowCache[glowKey] {
          outerGlow.contentsHeadroom = extended ? CGFloat(Self.peak) : 1
          outerGlow.contents = cached
        } else {
          outerGlow.contents = nil
          let pathCopy = localWindowPath.copy() ?? localWindowPath
          let targetSize = padded.size
          let peakHeadroom: CGFloat = extended ? CGFloat(Self.peak) : 1
          glowTask = Task.detached(priority: .userInitiated) { [weak self] in
            let image = Self.windowGlowComposite(
              localWindowPath: pathCopy, size: targetSize, extended: extended)
            guard !Task.isCancelled, let image else { return }
            await MainActor.run { [weak self] in
              guard let self else { return }
              if self.glowCache.count >= 24 { self.glowCache.removeAll() }
              self.glowCache[glowKey] = image
              guard self.lastGlowKey == glowKey, !self.outerGlow.isHidden else { return }
              CATransaction.begin()
              CATransaction.setDisableActions(true)
              self.outerGlow.contentsHeadroom = peakHeadroom
              self.outerGlow.contents = image
              CATransaction.commit()
            }
          }
        }
      }
      windowStroke.frame = padded
      strokeMask.frame = localBounds
      strokeMask.path = localWindowPath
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

  // Pre-render the exact Gaussian-blurred white halo + inner/outer tinted glow
  // at 0.5x scale into one HDR Float16 image so zero shadowRadius masks run live.
  nonisolated private static func windowGlowComposite(
    localWindowPath: CGPath, size: CGSize, extended: Bool
  ) -> CGImage? {
    let scale: CGFloat = 0.5
    let w = max(2, Int((size.width * scale).rounded(.up)))
    let h = max(2, Int((size.height * scale).rounded(.up)))
    let localBounds = CGRect(origin: .zero, size: size)
    let alphaSpace = CGColorSpaceCreateDeviceGray()
    guard let outerCtx = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
      space: alphaSpace, bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
      let innerCtx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: alphaSpace, bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
      let whiteCtx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: alphaSpace, bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
      let outerBytes = outerCtx.data?.assumingMemoryBound(to: UInt8.self),
      let innerBytes = innerCtx.data?.assumingMemoryBound(to: UInt8.self),
      let whiteBytes = whiteCtx.data?.assumingMemoryBound(to: UInt8.self)
    else { return nil }

    func drawBlur(
      _ ctx: CGContext, lineWidth: CGFloat, blur: CGFloat, opacity: CGFloat, clipExterior: Bool
    ) {
      ctx.saveGState()
      ctx.scaleBy(x: scale, y: scale)
      if clipExterior {
        let exterior = CGMutablePath()
        exterior.addRect(localBounds)
        exterior.addPath(localWindowPath)
        ctx.addPath(exterior)
        ctx.clip(using: .evenOdd)
      }
      ctx.setShadow(
        offset: .zero, blur: blur * 2 * scale,
        color: CGColor(gray: 1, alpha: opacity))
      ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
      ctx.setLineWidth(lineWidth)
      ctx.setLineJoin(.round)
      ctx.setLineCap(.round)
      ctx.addPath(localWindowPath)
      ctx.strokePath()
      ctx.restoreGState()
    }

    drawBlur(outerCtx, lineWidth: 3.5, blur: 9.0, opacity: 0.85, clipExterior: true)
    drawBlur(innerCtx, lineWidth: 2.2, blur: 5.5, opacity: 1.0, clipExterior: false)
    drawBlur(whiteCtx, lineWidth: 1.6, blur: 2.2, opacity: 0.8, clipExterior: false)

    let glowGain: Float = extended ? 2.45 : 1
    let strokePeak: Float = extended ? Self.peak : 1
    let topLeft = SIMD3<Float>(0.77, 0.91, 1)
    let topRight = SIMD3<Float>(1, 0.85, 0.86)
    let bottomLeft = SIMD3<Float>(1, 0.91, 0.73)
    let bottomRight = SIMD3<Float>(0.92, 0.83, 1)
    var data = Data(count: w * h * 8)
    let denomX = Float(max(1, w - 1))
    let denomY = Float(max(1, h - 1))
    data.withUnsafeMutableBytes { bytes in
      let pixels = bytes.bindMemory(to: SIMD4<Float16>.self)
      for row in 0..<h {
        let v = Float(row) / denomY
        let left = topLeft + (bottomLeft - topLeft) * v
        let right = topRight + (bottomRight - topRight) * v
        let rowOffset = row * w
        for col in 0..<w {
          let i = rowOffset + col
          let aO = Float(outerBytes[i]) / 255
          let aI = Float(innerBytes[i]) / 255
          // Soften the 0.5x white halo so the 2x vector windowStroke stays crisp.
          let aW = (Float(whiteBytes[i]) / 255) * 0.55
          if aO == 0 && aI == 0 && aW == 0 { continue }
          let u = Float(col) / denomX
          let tint = (left + (right - left) * u) * glowGain
          // Source-over composite: outerGlow, then windowGlow, then soft white halo.
          let tA = aI + aO * (1 - aI)
          let tRGB = tint * tA
          let outA = aW + tA * (1 - aW)
          let outRGB = SIMD3<Float>(repeating: strokePeak * aW) + tRGB * (1 - aW)
          pixels[i] = SIMD4(
            Float16(outRGB.x), Float16(outRGB.y), Float16(outRGB.z), Float16(outA))
        }
      }
    }
    return makeLinearImage(width: w, height: h, data: data, peak: strokePeak)
  }

  nonisolated private static func makeLinearImage(width: Int, height: Int, data: Data, peak: Float) -> CGImage? {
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
