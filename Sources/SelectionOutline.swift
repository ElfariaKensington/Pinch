import AppKit
import QuartzCore

/// A stretchable, linear-light border. Only the straight sections stretch during a drag.
@MainActor final class SelectionOutline {
  static let padding: CGFloat = 32
  // Linear luminance relative to display white, before display-specific tone mapping.
  private static let peak: Float = 7
  private let shade = CAShapeLayer()
  private let rim = CALayer()
  private let shimmer = CALayer()
  let glass = EdgeGlass()
  private var lastKey = -1
  private static var textures: [Int: CGImage] = [:]

  static func radius(_ rect: CGRect) -> CGFloat {
    min(20, floor(min(rect.width, rect.height) / 4))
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

  }

  // The presentation layer is the visible position even if another window was
  // targeted mid-flight. The model always holds the exact capture bounds.
  private func transition(_ layer: CALayer, key: String, duration: CFTimeInterval) {
    guard duration > 0 else {
      layer.removeAnimation(forKey: key)
      return
    }
    let motion = CABasicAnimation(keyPath: key)
    motion.fromValue = (layer.presentation() ?? layer).value(forKey: key)
    motion.duration = duration
    motion.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.24, 1)
    layer.add(motion, forKey: key)
  }

  func update(
    _ rect: CGRect, in bounds: CGRect, dim: Bool,
    extended: Bool, duration: CFTimeInterval
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let time = reduce || rect.isEmpty || rim.isHidden || rim.contents == nil ? 0 : duration
    let path = CGMutablePath()
    path.addRect(bounds)
    if !rect.isEmpty {
      let radius = Self.radius(rect)
      path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
    }
    shade.frame = bounds
    shade.isHidden = !dim
    transition(shade, key: "path", duration: time)
    shade.path = path
    for layer in [rim, shimmer] {
      transition(layer, key: "position", duration: time)
      transition(layer, key: "bounds", duration: time)
    }
    rim.isHidden = rect.isEmpty
    let animate =
      !rect.isEmpty && Self.radius(rect) == 20
      && !reduce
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
    glass.place(
      in: bounds, rect: rect, radius: rect.isEmpty ? 0 : Self.radius(rect), duration: time)
    guard !rect.isEmpty else { return }
    let r = Self.radius(rect)
    let key = Int(r) * 4 + (extended ? 1 : 0) + (animate ? 2 : 0)
    if key != lastKey {
      let cap = Self.padding + r
      let side = cap * 2 + 96
      let inset = cap / side
      for layer in [rim, shimmer] where layer === rim || animate {
        let alternate = layer === shimmer
        let cacheKey = key * 2 + (alternate ? 1 : 0)
        if Self.textures[cacheKey] == nil {
          Self.textures[cacheKey] = Self.texture(
            radius: r, side: side, extended: extended, alternate: alternate)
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

  private static func texture(radius: CGFloat, side: CGFloat, extended: Bool, alternate: Bool)
    -> CGImage?
  {
    let count = Int(side * 2)
    let half = Float(side) * 0.5
    let r = Float(radius)
    let inner = half - Float(padding) - r
    let rose: SIMD3<Float> = alternate ? [1, 0.50, 0.33] : [1, 0.22, 0.53]
    let iris: SIMD3<Float> = alternate ? [0.85, 0.26, 1] : [0.28, 0.34, 1]
    let honey: SIMD3<Float> = alternate ? [1, 0.34, 0.46] : [1, 0.70, 0.25]
    let peach: SIMD3<Float> = alternate ? [1, 0.68, 0.29] : [1, 0.89, 0.65]
    let white = SIMD3<Float>(repeating: 1)
    let peak = extended ? Self.peak : 1
    var data = Data(count: count * count * 8)
    data.withUnsafeMutableBytes { bytes in
      let pixels = bytes.bindMemory(to: SIMD4<Float16>.self)
      for row in 0..<count {
        let y = (Float(row) + 0.5) * 0.5 - half
        let dy = abs(y) - inner
        let v = min(1, max(0, 0.5 + y / (2 * inner)))
        let left = rose + (honey - rose) * v
        let right = iris + (peach - iris) * v
        for col in 0..<count {
          let x = (Float(col) + 0.5) * 0.5 - half
          let dx = abs(x) - inner
          let d = sqrtf(max(dx, 0) * max(dx, 0) + max(dy, 0) * max(dy, 0)) + min(0, max(dx, dy)) - r
          if abs(d) >= Float(padding) { continue }
          let u = min(1, max(0, 0.5 + x / (2 * inner)))
          let tint = left + (right - left) * u
          // Soft violet fades toward the top right. Keep the warm lower edge brighter.
          let intensity: Float = extended ? 1 - 0.30 * u * (1 - v) : 1
          let core = min(1, max(0, (1.21 - abs(d)) * 2))
          // Composite a bright inner halo and a diffused outer wash in linear light.
          // Narrow the spill inside the selection so text near the edge stays clear.
          let distance = d > 0 ? d : d * 1.65
          let squared = distance * distance
          let bloom =
            0.48 * expf(-squared / 7) + 0.35 * expf(-squared / 52)
            + 0.16 * expf(-squared / 210)
          let glow = bloom * (d > 0 ? 1 : 0.72) * (1 - core)
          let hue = tint * tint
          let light = (white * 0.58 + tint * 0.42) * (peak * intensity * core)
          let rgb = light + hue * (glow * (extended ? 4.9 * intensity : 1))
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
}
