import AppKit
import CoreImage
import IOSurface
import Metal
import ScreenCaptureKit

// ScreenCaptureKit and Metal use top-left pixel coordinates. Round the endpoints
// once, then derive both the AppKit hole and all four strips from those pixels.
struct LensLayout: Equatable {
  let area: CGRect
  let scale: CGFloat
  let canvas: CGRect
  let bevel: CGFloat

  init(_ rect: CGRect, in canvas: CGRect, scale: CGFloat) {
    self.canvas = canvas
    self.scale = scale
    let left = ((rect.minX - canvas.minX) * scale).rounded()
    let top = ((canvas.maxY - rect.maxY) * scale).rounded()
    let right = ((rect.maxX - canvas.minX) * scale).rounded()
    let bottom = ((canvas.maxY - rect.minY) * scale).rounded()
    area = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    bevel = SelectionOutline.bevelWidth(
      CGRect(
        x: 0, y: 0, width: area.width / scale, height: area.height / scale))
  }

  var rect: CGRect {
    CGRect(
      x: canvas.minX + area.minX / scale, y: canvas.maxY - area.maxY / scale,
      width: area.width / scale, height: area.height / scale)
  }

  var depth: CGFloat { ceil(bevel * scale) }

  var strips: [CGRect] {
    let w = area.width
    let h = area.height
    let d = depth
    return [
      CGRect(x: 0, y: 0, width: w, height: d),
      CGRect(x: 0, y: h - d, width: w, height: d),
      CGRect(x: 0, y: d, width: d, height: h - 2 * d),
      CGRect(x: w - d, y: d, width: d, height: h - 2 * d),
    ]
  }
}

// One fixed-size atlas per frame. The two vertical edges are transposed so the
// same buffer pool works for every selection size, including during a resize.
final class LensRenderer: @unchecked Sendable {
  private let pipeline: MTLComputePipelineState
  private let queue: MTLCommandQueue
  private let pool: CVPixelBufferPool

  init?(size: CGSize, scale: CGFloat) throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
    else { return nil }
    let library = try device.makeLibrary(source: Self.shader, options: nil)
    guard let function = library.makeFunction(name: "glass") else { return nil }
    pipeline = try device.makeComputePipelineState(function: function)
    self.queue = queue
    let attributes: [CFString: Any] = [
      kCVPixelBufferWidthKey: Int(max(size.width, size.height)),
      kCVPixelBufferHeightKey: 4 * Int(ceil(SelectionOutline.maxBevelWidth * scale)),
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
      kCVPixelBufferMetalCompatibilityKey: true,
    ]
    var result: CVPixelBufferPool?
    guard
      CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &result) == kCVReturnSuccess,
      let result
    else { return nil }
    pool = result
  }

  private func texture(_ pixels: CVPixelBuffer, usage: MTLTextureUsage) -> MTLTexture? {
    guard let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return nil }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: CVPixelBufferGetWidth(pixels),
      height: CVPixelBufferGetHeight(pixels), mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = usage
    return queue.device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0)
  }

  // Keep both pool leases until the GPU has finished reading and writing.
  struct Frame: @unchecked Sendable {
    let pixels: CVPixelBuffer
    var surface: IOSurfaceRef { CVPixelBufferGetIOSurface(pixels)!.takeUnretainedValue() }
  }

  func render(_ source: Frame, layout: LensLayout, completion: @escaping @Sendable (Frame?) -> Void)
  {
    var buffer: CVPixelBuffer?
    let limit = [kCVPixelBufferPoolAllocationThresholdKey: 6] as CFDictionary
    let box = layout.area
    let d = Int(layout.depth)
    let length = Int(max(box.width, box.height - 2 * layout.depth))
    guard d > 0, let input = texture(source.pixels, usage: .shaderRead),
      CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer) == 0,
      let buffer, let atlas = texture(buffer, usage: .shaderWrite),
      length <= atlas.width, 4 * d <= atlas.height,
      let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
    else {
      completion(nil)
      return
    }
    let frame = Frame(pixels: buffer)
    if let profile = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() {
      IOSurfaceSetValue(frame.surface, kIOSurfaceColorSpace, profile)
    }
    var region = SIMD4<Float>(Float(box.minX), Float(box.minY), Float(box.width), Float(box.height))
    var bevel = Float(layout.bevel * layout.scale)
    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(input, index: 0)
    encoder.setTexture(atlas, index: 1)
    encoder.setBytes(&region, length: MemoryLayout.size(ofValue: region), index: 0)
    encoder.setBytes(&bevel, length: MemoryLayout.size(ofValue: bevel), index: 1)
    encoder.dispatchThreads(
      MTLSize(width: length, height: d, depth: 4),
      threadsPerThreadgroup: MTLSize(width: 32, height: 4, depth: 1))
    encoder.endEncoding()
    command.addCompletedHandler { result in
      withExtendedLifetime(source) { completion(result.status == .completed ? frame : nil) }
    }
    command.commit()
  }

  private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void glass(texture2d<float, access::sample> scene [[texture(0)]],
                      texture2d<float, access::write> atlas [[texture(1)]],
                      constant float4 &box [[buffer(0)]], constant float &bevel [[buffer(1)]],
                      uint3 id [[thread_position_in_grid]]) {
      uint band = uint(ceil(bevel));
      uint2 dst = uint2(id.x, id.z * band + id.y);
      float2 size = box.zw;
      float2 p = float2(id.xy) + 0.5f;
      if (id.z < 2) {
        if (p.x >= size.x) return;
        if (id.z == 1) p.y += size.y - band;
      } else {
        if (p.x >= size.y - 2 * band) return;
        p = p.yx + float2(id.z == 3 ? size.x - band : 0.0f, band);
      }

      // The square bevel reaches both edges right into the corner. Blend
      // displacement directions there so the two strips meet without a seam.
      float2 center = p - 0.5f * size;
      float2 arc = max(abs(center) - (0.5f * size - bevel), 0.0f);
      float dist = length(arc);
      float depth = bevel - max(arc.x, arc.y);
      if (depth < -0.5f || dist < 0.001f) {
        atlas.write(float4(0), dst);
        return;
      }
      float2 normal = sign(center) * arc / dist;
      float t = saturate(depth / bevel);
      float roll = (1.0f - t) * (1.0f - t);
      // The sampled depth must increase toward the center. A quadratic
      // offset k*r*(1-t)^2 has minimum slope 1-2k after adding the depth.
      // Keep k below 0.5 so a moving edge never mirrors a glyph or line.
      float2 shift = (0.14f * normal + 0.12f * center / size) * bevel * roll;
      float2 uv = box.xy + p - shift;
      constexpr sampler tap(coord::pixel, filter::linear, address::clamp_to_edge);
      float3 bent = scene.sample(tap, uv).rgb;
      float3 flat = scene.sample(tap, box.xy + p).rgb;
      // Refraction changes sampling position, never exposure. On a flat
      // surface leave the original (possibly HDR) desktop visible through
      // the glass instead of replacing it with the SDR preview texture.
      float3 delta = abs(bent - flat);
      float coverage = smoothstep(0.001f, 0.016f, max(delta.r, max(delta.g, delta.b)));
      float reflection = 0.095f * roll * (0.65f - 0.35f * normal.y);
      float fade = min(0.78f, 1.0f - 2.5f / max(4.0f, bevel));
      float weight = smoothstep(-0.5f, 0.5f, depth) * (1.0f - smoothstep(fade, 1.0f, t));
      float4 refracted = float4(bent, 1.0f) * coverage;
      atlas.write(mix(refracted, float4(1), reflection) * weight, dst);
    }
    """
}

// The main actor owns both clocks. Replace pending input with the latest frame
// and submit at most one render per display refresh.
@MainActor final class SelectionLens: NSObject, SCStreamOutput, SCStreamDelegate {
  let layer = CALayer()
  private let edges = (0..<4).map { _ in CALayer() }
  private var screen: NSScreen?
  private var still: CGImage?
  private var stream: SCStream?
  private var connection: Task<Void, Never>?
  private var renderer: LensRenderer?
  private var desktop: LensRenderer.Frame?
  private var front: LensRenderer.Frame?
  private var generation = 0
  private var submission = 0
  private var busy = false
  private var renderMisses = 0
  private var needsPaint = true
  private var retries = 0
  private var link: CADisplayLink?
  private var target = CGRect.zero
  private var canvas = CGRect.zero
  private var visible = CGRect.zero
  private var motion: (from: CGRect, start: CFTimeInterval, duration: CFTimeInterval)?
  private var paint: ((CGRect) -> Void)?

  override init() {
    super.init()
    layer.isHidden = true
    for (index, edge) in edges.enumerated() {
      if index >= 2 {
        edge.setAffineTransform(CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 0, ty: 0))
      }
      edge.minificationFilter = .nearest
      edge.magnificationFilter = .nearest
      layer.addSublayer(edge)
    }
  }

  // Use the same source for the bevel and the selection. There must be
  // no live stream peeking through a frozen frame.
  func useStill(_ image: CGImage?) {
    guard still !== image else { return }
    disconnect()
    retries = 0
    still = image
    if !target.isEmpty {
      show(target)
      start()
    }
  }

  func attach(to display: NSScreen) {
    screen = display
    if !target.isEmpty { start() }
  }

  func place(
    in bounds: CGRect, rect: CGRect, duration: CFTimeInterval,
    paint: @escaping (CGRect) -> Void
  ) {
    guard !rect.isEmpty else {
      stop()
      paint(rect)
      return
    }
    self.paint = paint
    needsPaint = true
    target = rect
    canvas = bounds
    if duration > 0, !visible.isEmpty, visible != target {
      motion = (visible, CACurrentMediaTime(), duration)
    } else {
      motion = nil
    }
    if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
      if renderer != nil || stream != nil || connection != nil { disconnect() }
    } else {
      start()
    }
    if motion == nil && desktop == nil {
      show(rect)
    } else {
      requestFrame()
    }
  }

  private func requestFrame() {
    if link == nil, let display = screen ?? NSScreen.main {
      let clock = display.displayLink(target: self, selector: #selector(tick(_:)))
      clock.add(to: .main, forMode: .common)
      link = clock
    }
    link?.isPaused = false
  }

  private func position(at time: CFTimeInterval) -> CGRect {
    guard let motion else { return target }
    let fraction = max(0, (time - motion.start) / motion.duration)
    if fraction >= 1 {
      self.motion = nil
      return target
    }
    let t = CGFloat(1 - pow(1 - fraction, 3))
    let from = motion.from
    return CGRect(
      x: from.minX + (target.minX - from.minX) * t,
      y: from.minY + (target.minY - from.minY) * t,
      width: from.width + (target.width - from.width) * t,
      height: from.height + (target.height - from.height) * t)
  }

  @objc private func tick(_ clock: CADisplayLink) {
    guard !busy else { return }
    let rect = position(at: clock.targetTimestamp)
    clock.isPaused = motion == nil
    let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
    let layout = LensLayout(rect, in: canvas, scale: scale)
    guard let renderer, let desktop, layout.depth > 0 else {
      show(layout.rect)
      return
    }
    busy = true
    let token = submission
    let destination = target
    renderer.render(desktop, layout: layout) { [weak self] frame in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.submission == token else { return }
        self.busy = false
        // A new animated destination starts at the last *displayed* frame.
        if self.motion != nil && destination != self.target { return }
        // A busy surface pool can miss a refresh. Retry even on a static
        // desktop, keeping the complete previous frame until the next tick.
        if frame == nil && self.renderMisses < 2 {
          self.renderMisses += 1
          self.requestFrame()
          return
        }
        if frame != nil { self.renderMisses = 0 }
        self.show(layout.rect, frame: frame, layout: layout)
      }
    }
  }

  // Commit the hole, glow and all four atlas crops together.
  private func show(_ rect: CGRect, frame: LensRenderer.Frame? = nil, layout: LensLayout? = nil) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if needsPaint || visible != rect {
      needsPaint = false
      visible = rect
      paint?(rect)
      layer.frame = rect
    }
    layer.isHidden = frame == nil
    front = frame
    guard let frame, let layout else {
      for edge in edges { edge.contents = nil }
      return
    }
    let width = CGFloat(CVPixelBufferGetWidth(frame.pixels))
    let height = CGFloat(CVPixelBufferGetHeight(frame.pixels))
    let scale = layout.scale
    for (index, strip) in layout.strips.enumerated() {
      let length = index < 2 ? strip.width : strip.height
      let edge = edges[index]
      edge.bounds = CGRect(x: 0, y: 0, width: length / scale, height: layout.depth / scale)
      edge.position = CGPoint(x: strip.midX / scale, y: rect.height - strip.midY / scale)
      edge.contentsScale = scale
      // On this unflipped AppKit layer, contentsRect measures from the bottom.
      edge.contentsRect = CGRect(
        x: 0, y: 1 - CGFloat(index + 1) * layout.depth / height,
        width: length / width, height: layout.depth / height)
      edge.contents = frame.surface
    }
  }

  private enum Failure: Error { case unavailable }

  private func start() {
    guard let screen, renderer == nil, stream == nil, connection == nil, retries < 3,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    else { return }
    let size = screen.convertRectToBacking(screen.frame).size
    let scale = screen.backingScaleFactor
    let delay = retries * 150
    let token = generation
    let still = self.still
    connection = Task { [weak self] in
      do {
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        if let still {
          let (renderer, frame) = try await Task.detached {
            var pixels: CVPixelBuffer?
            let attributes: [CFString: Any] = [
              kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
              kCVPixelBufferMetalCompatibilityKey: true,
            ]
            guard CVPixelBufferCreate(nil, Int(size.width), Int(size.height),
              kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixels) == kCVReturnSuccess,
              let pixels, let renderer = try LensRenderer(size: size, scale: scale)
            else { throw Failure.unavailable }
            CIContext().render(CIImage(cgImage: still), to: pixels,
              bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return (renderer, LensRenderer.Frame(pixels: pixels))
          }.value
          try Task.checkCancellation()
          guard let self, self.generation == token else { return }
          self.connection = nil
          self.renderer = renderer
          self.desktop = frame
          self.requestFrame()
          return
        }
        let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        guard let display = list.displays.first(where: { $0.displayID == number.uint32Value }),
          let owner = (list.applications + list.windows.compactMap(\.owningApplication))
            .first(where: { $0.processID == getpid() })
        else { throw Failure.unavailable }
        let filter = SCContentFilter(
          display: display, excludingApplications: [owner], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 4
        let renderer = try await Task.detached {
          try LensRenderer(size: size, scale: scale)
        }.value
        try Task.checkCancellation()
        guard let self, let renderer else { throw Failure.unavailable }
        let feed = SCStream(filter: filter, configuration: config, delegate: self)
        try feed.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        self.renderer = renderer
        self.stream = feed
        try await feed.startCapture()
        guard self.generation == token else {
          try? await feed.stopCapture()
          return
        }
        self.connection = nil
      } catch {
        if self?.generation == token { self?.retry() }
      }
    }
  }

  nonisolated func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    guard type == .screen, sample.isValid,
      let tags = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      let status = tags.first?[.status] as? Int,
      let state = SCFrameStatus(rawValue: status), state != .idle
    else { return }
    MainActor.assumeIsolated {
      guard self.stream === stream else { return }
      if state == .complete, let pixels = sample.imageBuffer {
        retries = 0
        desktop = LensRenderer.Frame(pixels: pixels)
        requestFrame()
      } else if state == .stopped {
        retry()
      } else if state == .blank || state == .suspended {
        clearFrame()
        show(target)
      }
    }
  }

  nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
    let id = ObjectIdentifier(stream)
    DispatchQueue.main.async { [weak self] in
      if let self, let current = self.stream, ObjectIdentifier(current) == id { self.retry() }
    }
  }

  private func retry() {
    disconnect()
    retries += 1
    show(target)
    start()
  }

  // Discard Metal completions for a different window. Continuous region
  // drags still display completed frames while the next sample is pending.
  func discardPreviousWindow() {
    submission += 1
    busy = false
  }

  private func clearFrame() {
    motion = nil
    submission += 1
    renderMisses = 0
    desktop = nil
    busy = false
  }

  private func disconnect() {
    generation += 1
    connection?.cancel()
    connection = nil
    if let stream {
      try? stream.removeStreamOutput(self, type: .screen)
      stream.stopCapture(completionHandler: nil)
    }
    stream = nil
    renderer = nil
    clearFrame()
  }

  func stop() {
    disconnect()
    retries = 0
    link?.invalidate()
    link = nil
    paint = nil
    target = .zero
    show(.zero)
  }
}
