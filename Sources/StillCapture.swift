import AppKit
import ScreenCaptureKit

// Resolve the live target only when the user confirms the selection.
struct StillCapture {
  struct Options {
    let hdr: Bool
    let pointer: Bool
    let shadow: Bool
  }

  struct Exposure {
    let standard: CGImage
    let extended: CGImage?

    func image(hdr: Bool) -> CGImage {
      hdr ? extended ?? standard : standard
    }
  }

  private let content: ScreenCaptureKit.SCShareableContent

  static func available() async throws -> StillCapture {
    let content = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    return StillCapture(content: content)
  }

  func expose(displayID: CGDirectDisplayID, options: Options)
    async throws -> Exposure
  {
    guard let display = content.displays.first(where: { $0.displayID == displayID })
    else { throw Problem("The display was disconnected.") }
    let excluded = content.applications.filter { $0.processID == getpid() }
    let filter = SCContentFilter(
      display: display, excludingApplications: excluded, exceptingWindows: [])
    filter.includeMenuBar = true
    return try await capture(filter, options: options, window: false)
  }

  func expose(windowID: CGWindowID, options: Options)
    async throws -> Exposure
  {
    guard let window = content.windows.first(where: { $0.windowID == windowID })
    else { throw Problem("The selected window is no longer available.") }
    return try await capture(
      SCContentFilter(desktopIndependentWindow: window),
      options: options, window: true)
  }

  private func capture(_ filter: SCContentFilter, options: Options, window: Bool)
    async throws -> Exposure
  {
    try Task.checkCancellation()
    let config = Self.configuration(options)
    config.ignoreShadows = window && !options.shadow
    // Keep backing resolution, including any shadow margin.
    let output = try await SCScreenshotManager.captureScreenshot(
      contentFilter: filter, configuration: config)
    return try Self.exposure(output)
  }

  private static func configuration(_ options: Options) -> SCScreenshotConfiguration {
    let config = SCScreenshotConfiguration()
    config.showsCursor = options.pointer
    config.includeChildWindows = true
    config.displayIntent = .canonical
    // Use the compositor's SDR rendering for the HEIC base. Tone mapping
    // the full display headroom again can darken ordinary UI colors.
    config.dynamicRange = options.hdr ? .bothSDRAndHDR : .sdr
    return config
  }

  private static func exposure(_ output: SCScreenshotOutput) throws -> Exposure {
    try Task.checkCancellation()
    guard let base = output.sdrImage ?? output.hdrImage
    else { throw Problem("The system returned an empty screenshot.") }
    return Exposure(standard: base, extended: output.hdrImage)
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
