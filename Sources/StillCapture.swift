import AppKit
import ScreenCaptureKit

// A still is a single exposure. Never ask the live desktop for the contents
// of a region after the user has dragged across it.
struct StillCapture {
  struct Options: Equatable {
    let hdr: Bool
    let pointer: Bool
    let shadow: Bool
  }

  struct Exposure {
    let standard: CGImage
    let extended: CGImage?
    let options: Options

    func image(hdr: Bool) -> CGImage {
      hdr ? extended ?? standard : standard
    }
  }

  struct Selection {
    let displays: [CGDirectDisplayID: Exposure]
    let window: (id: CGWindowID, exposure: Exposure)?

    func exposure(displayID: CGDirectDisplayID, windowID: CGWindowID?, options: Options)
      -> Exposure?
    {
      if let windowID {
        guard let window, window.id == windowID,
          window.exposure.options.shadow == options.shadow,
          window.exposure.options.pointer == options.pointer
        else { return nil }
        return window.exposure
      }
      guard let display = displays[displayID], display.options.pointer == options.pointer
      else { return nil }
      return display
    }
  }

  private let content: ScreenCaptureKit.SCShareableContent

  static func available() async throws -> StillCapture {
    let content = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    return StillCapture(content: content)
  }

  // Ask for all displays concurrently, before ordering any panel. The window
  // under the pointer gets its own isolated image for Space and window mode.
  // It may be unshareable. That must never prevent a display capture.
  static func prepare(
    displays: [CGDirectDisplayID], windowID: CGWindowID?, options: Options,
    allowFormatChange: Bool, excludeOwnWindows: Bool
  ) async throws -> Selection {
    // When there are no Pinch windows, the display shot can start right away.
    // Listing shareable windows first can cost several frames on a cold start.
    let filtered = excludeOwnWindows ? try await available() : nil
    async let window = initialWindow(
      windowID, options: options, both: allowFormatChange, using: filtered)
    let images = try await withThrowingTaskGroup(of: (CGDirectDisplayID, Exposure).self) { group in
      for id in displays {
        group.addTask {
          if let filtered {
            let shot = try await filtered.expose(
              displayID: id, options: options, both: allowFormatChange)
            return (id, shot)
          }
          try Task.checkCancellation()
          let bounds = CGDisplayBounds(id)
          guard !bounds.isEmpty else { throw Problem("The display was disconnected.") }
          let config = configuration(options, both: allowFormatChange)
          let output = try await SCScreenshotManager.captureScreenshot(
            rect: bounds, configuration: config)
          return (id, try exposure(output, options: options))
        }
      }
      var result: [CGDirectDisplayID: Exposure] = [:]
      for try await (id, image) in group { result[id] = image }
      return result
    }
    return await Selection(displays: images, window: window)
  }

  private static func initialWindow(
    _ id: CGWindowID?, options: Options, both: Bool, using capture: StillCapture?
  ) async
    -> (CGWindowID, Exposure)?
  {
    guard let id else { return nil }
    do {
      let source: StillCapture
      if let capture { source = capture } else { source = try await available() }
      return (id, try await source.expose(windowID: id, options: options, both: both))
    } catch { return nil }
  }

  func expose(displayID: CGDirectDisplayID, options: Options, both: Bool = false)
    async throws -> Exposure
  {
    guard let display = content.displays.first(where: { $0.displayID == displayID })
    else { throw Problem("The display was disconnected.") }
    let excluded = content.applications.filter { $0.processID == getpid() }
    let filter = SCContentFilter(
      display: display, excludingApplications: excluded, exceptingWindows: [])
    filter.includeMenuBar = true
    return try await capture(filter, options: options, both: both, window: false)
  }

  func expose(windowID: CGWindowID, options: Options, both: Bool = false)
    async throws -> Exposure
  {
    guard let window = content.windows.first(where: { $0.windowID == windowID })
    else { throw Problem("The selected window is no longer available.") }
    return try await capture(
      SCContentFilter(desktopIndependentWindow: window),
      options: options, both: both, window: true)
  }

  private func capture(_ filter: SCContentFilter, options: Options, both: Bool, window: Bool)
    async throws -> Exposure
  {
    try Task.checkCancellation()
    let config = Self.configuration(options, both: both)
    config.ignoreShadows = window && !options.shadow
    // Keep backing resolution, including any shadow margin.
    let output = try await SCScreenshotManager.captureScreenshot(
      contentFilter: filter, configuration: config)
    return try Self.exposure(output, options: options)
  }

  private static func configuration(_ options: Options, both: Bool) -> SCScreenshotConfiguration {
    let config = SCScreenshotConfiguration()
    config.showsCursor = options.pointer
    config.includeChildWindows = true
    config.displayIntent = .canonical
    // Use the compositor's SDR rendering for the HEIC base. Tone mapping
    // the full display headroom again can darken ordinary UI colors.
    config.dynamicRange = both || options.hdr ? .bothSDRAndHDR : .sdr
    return config
  }

  private static func exposure(_ output: SCScreenshotOutput, options: Options) throws -> Exposure {
    try Task.checkCancellation()
    guard let base = output.sdrImage ?? output.hdrImage
    else { throw Problem("The system returned an empty screenshot.") }
    return Exposure(standard: base, extended: output.hdrImage, options: options)
  }

  static func crop(_ image: CGImage, region: CGRect?, displaySize: CGSize) throws -> CGImage {
    guard let region else { return image }
    let bounds = CGRect(origin: .zero, size: displaySize)
    guard !region.isEmpty, bounds.contains(region) else { throw Problem("Invalid capture area.") }
    let sx = CGFloat(image.width) / displaySize.width
    let sy = CGFloat(image.height) / displaySize.height
    let left = (region.minX * sx).rounded()
    let top = ((displaySize.height - region.maxY) * sy).rounded()
    let pixels = CGRect(
      x: left, y: top,
      width: (region.maxX * sx).rounded() - left,
      height: ((displaySize.height - region.minY) * sy).rounded() - top)
    guard !pixels.isEmpty, let result = image.cropping(to: pixels)
    else { throw Problem("Could not crop the selected area.") }
    return result
  }
}
