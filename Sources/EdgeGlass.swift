import AppKit
import Metal
import QuartzCore
import ScreenCaptureKit

// Keep the selection transparent. Only a narrow band on the inside of its
// perimeter samples the moving desktop. Nothing is written to a capture file.
@MainActor final class EdgeGlass: NSObject, SCStreamOutput, SCStreamDelegate {
  let layer = CAMetalLayer()
  private var stream: SCStream?
  private var starting: Task<Void, Never>?
  private var screen: NSScreen?
  private var source: CVPixelBuffer?
  private var bounds = CGRect.zero
  private var box = CGRect.zero
  private var radius: CGFloat = 0
  private var cache: CVMetalTextureCache?
  private var pending = false

  // Metal reads these immutable buffers until its command completes.
  private struct FrameLease: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let texture: CVMetalTexture
  }

  private static let device = MTLCreateSystemDefaultDevice()
  private static let queue = device?.makeCommandQueue()
  private static let pipeline: MTLRenderPipelineState? = {
    guard let device else { return nil }
    do {
      let shader = try device.makeLibrary(source: program, options: nil)
      let desc = MTLRenderPipelineDescriptor()
      desc.vertexFunction = shader.makeFunction(name: "strip")
      desc.fragmentFunction = shader.makeFunction(name: "refractEdge")
      desc.colorAttachments[0].pixelFormat = .bgra8Unorm
      return try device.makeRenderPipelineState(descriptor: desc)
    } catch {
      NSLog("Pinch glass unavailable: %@", error.localizedDescription)
      return nil
    }
  }()

  override init() {
    super.init()
    layer.device = Self.device
    layer.pixelFormat = .bgra8Unorm
    layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    layer.isOpaque = false
    layer.isHidden = true
    layer.maximumDrawableCount = 2
    if let device = Self.device { CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) }
  }

  func attach(to screen: NSScreen) {
    self.screen = screen
    beginIfNeeded()
  }

  func place(in bounds: CGRect, rect: CGRect, radius: CGFloat, duration: CFTimeInterval) {
    self.bounds = bounds
    self.box = rect
    self.radius = radius
    guard !rect.isEmpty else {
      stop()
      return
    }
    layer.frame = bounds
    if duration > 0 {
      // Do not stretch a previous window's pixels across a transition.
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.toValue = 1
      fade.beginTime = CACurrentMediaTime() + duration * 0.75
      fade.fillMode = .backwards
      fade.duration = 0.08
      layer.add(fade, forKey: "settle")
    } else {
      layer.removeAnimation(forKey: "settle")
    }
    beginIfNeeded()
    render()
  }

  private func beginIfNeeded() {
    guard let screen, !box.isEmpty, starting == nil, stream == nil, Self.pipeline != nil,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    else { return }
    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber)
      .uint32Value
    starting = Task { [weak self] in
      do {
        let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        guard !Task.isCancelled, let self,
          let display = list.displays.first(where: { $0.displayID == id })
        else { return }
        let excluded = list.applications.filter { $0.processID == getpid() }
        guard !excluded.isEmpty else { return }
        let filter = SCContentFilter(
          display: display, excludingApplications: excluded, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.capturesAudio = false
        config.width = Int(screen.frame.width * screen.backingScaleFactor)
        config.height = Int(screen.frame.height * screen.backingScaleFactor)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 3
        let feed = SCStream(filter: filter, configuration: config, delegate: self)
        try feed.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        self.stream = feed
        try await feed.startCapture()
        if Task.isCancelled { try? await feed.stopCapture() }
      } catch {
        if !Task.isCancelled { self?.stop() }
      }
    }
  }

  func stop() {
    starting?.cancel()
    starting = nil
    let old = stream
    stream = nil
    source = nil
    layer.isHidden = true
    if let old {
      try? old.removeStreamOutput(self, type: .screen)
      old.stopCapture { _ in }
    }
  }

  nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
    Task { @MainActor [weak self] in
      if self?.stream === stream { self?.stop() }
    }
  }

  nonisolated func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, let image = sample.imageBuffer,
      let metadata =
        (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]])?.first,
      metadata[.status] as? Int == SCFrameStatus.complete.rawValue
    else { return }
    MainActor.assumeIsolated {
      guard self.stream === stream else { return }
      source = image
      render()
    }
  }

  private func render() {
    guard !pending, source != nil, !box.isEmpty else { return }
    pending = true
    DispatchQueue.main.async { [weak self] in
      self?.pending = false
      self?.drawFrame()
    }
  }

  private func drawFrame() {
    guard let source, let cache, !box.isEmpty, let pipeline = Self.pipeline,
      let command = Self.queue?.makeCommandBuffer()
    else { return }
    let w = CVPixelBufferGetWidth(source)
    let h = CVPixelBufferGetHeight(source)
    var wrapper: CVMetalTexture?
    guard
      CVMetalTextureCacheCreateTextureFromImage(
        nil, cache, source, nil, .bgra8Unorm, w, h, 0, &wrapper) == kCVReturnSuccess,
      let wrapper, let texture = CVMetalTextureGetTexture(wrapper)
    else { return }
    let scale = CGFloat(w) / bounds.width
    let size = CGSize(width: w, height: h)
    if layer.drawableSize != size { layer.drawableSize = size }
    guard let drawable = layer.nextDrawable() else { return }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
    var boxPixels = SIMD4<Float>(
      Float(box.midX * scale), Float((bounds.height - box.midY) * scale),
      Float(box.width * scale / 2), Float(box.height * scale / 2))
    var screenPixels = SIMD4<Float>(Float(w), Float(h), Float(radius * scale), Float(scale))
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBytes(&boxPixels, length: 16, index: 0)
    encoder.setVertexBytes(&screenPixels, length: 16, index: 1)
    encoder.setFragmentBytes(&boxPixels, length: 16, index: 0)
    encoder.setFragmentBytes(&screenPixels, length: 16, index: 1)
    encoder.setFragmentTexture(texture, index: 0)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 24)
    encoder.endEncoding()
    let lease = FrameLease(pixels: source, texture: wrapper)
    command.addCompletedHandler { _ in withExtendedLifetime(lease) {} }
    command.present(drawable)
    command.commit()
    if layer.isHidden {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.isHidden = false
      CATransaction.commit()
    }
  }

  // Four non-overlapping strips keep the center free of fragment work.
  private static let program = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 strip(uint id [[vertex_id]], constant float4& b [[buffer(0)]],
                        constant float4& s [[buffer(1)]]) {
      const float2 unit[6] = {{0,0},{1,0},{0,1},{0,1},{1,0},{1,1}};
      float2 lo=b.xy-b.zw, hi=b.xy+b.zw;
      float d=min(min(b.z,b.w),s.z+27*s.w);
      switch (id/6) {
        case 0: hi.y=lo.y+d; break;
        case 1: lo.y=hi.y-d; break;
        case 2: hi.x=lo.x+d; lo.y+=d; hi.y-=d; break;
        default: lo.x=hi.x-d; lo.y+=d; hi.y-=d; break;
      }
      float2 p=mix(lo,hi,unit[id%6])/s.xy;
      return float4(p.x*2-1,1-p.y*2,0,1);
    }
    fragment float4 refractEdge(float4 position [[position]],
                      constant float4& b [[buffer(0)]], constant float4& s [[buffer(1)]],
                      texture2d<float> image [[texture(0)]]) {
      float2 p=position.xy-b.xy;
      float2 q=abs(p)-b.zw+s.z;
      float2 arc=max(q,float2(0));
      float d=s.z-length(arc)-min(max(q.x,q.y),0.0f);
      float band=min(24.0f*s.w,min(b.z,b.w)*0.65f);
      if (d<=0 || d>=band) discard_fragment();
      float2 n=sign(p)*(length(arc)>0.001f ? normalize(arc) :
                   (q.x>q.y ? float2(1,0) : float2(0,1)));
      float t=d/band;
      // A rolled lens concentrates the bend near the rim. The tangential
      // component bows straight lines and curls into the rounded corners.
      float2 tangent=float2(-n.y,n.x);
      float along=dot(p/b.zw,tangent);
      float corner=smoothstep(0.55f,1.0f,abs(along));
      float bell=sin(M_PI_F*powr(t,0.68f));
      float lens=bell*bell*(1.0f-0.35f*t);
      float bend=band*lens*(0.43f+0.12f*corner);
      float sweep=band*0.125f*bell*sin(M_PI_F*along);
      float2 focus=position.xy+n*bend+tangent*sweep;
      constexpr sampler linearSampler(coord::normalized,address::clamp_to_edge,filter::linear);
      float2 dispersion=n*bend*0.042f;
      float3 color=float3(image.sample(linearSampler,(focus+dispersion)/s.xy).r,
                          image.sample(linearSampler,focus/s.xy).g,
                          image.sample(linearSampler,(focus-dispersion)/s.xy).b);
      float glint=0.13f*exp(-powr(abs(t-0.28f)*14.0f,2.0f));
      color=mix(color*(0.95f-0.08f*lens),float3(1),glint);
      float opacity=smoothstep(0.0f,0.09f,t)*(1-smoothstep(0.67f,1.0f,t));
      return float4(color*opacity,opacity);
    }
    """
}
