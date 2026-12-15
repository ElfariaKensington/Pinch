import AVFoundation
import AppKit
import CoreImage
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

struct Problem: LocalizedError {
  var errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

struct Target {
  var filter: SCContentFilter
  var pixels: CGSize
  var crop: CGRect?
  var isWindow: Bool
  init(display: SCDisplay, crop: CGRect?, scale: CGFloat, excluding apps: [SCRunningApplication]) {
    filter = SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
    self.crop = crop
    isWindow = false
    let size = crop?.size ?? CGSize(width: display.width, height: display.height)
    pixels = CGSize(width: size.width * scale, height: size.height * scale)
  }
  init(window: SCWindow, scale: CGFloat) {
    filter = SCContentFilter(desktopIndependentWindow: window)
    pixels = CGSize(width: window.frame.width * scale, height: window.frame.height * scale)
    isWindow = true
  }

  func image(pointer: Bool, hdr: Bool, shadow: Bool) async throws -> CGImage {
    let config =
      hdr
      ? SCStreamConfiguration(preset: .captureHDRScreenshotCanonicalDisplay)
      : SCStreamConfiguration()
    config.width = Int(pixels.width.rounded())
    config.height = Int(pixels.height.rounded())
    config.showsCursor = pointer
    config.ignoreShadowsSingleWindow = !shadow
    config.includeChildWindows = isWindow
    if let crop { config.sourceRect = crop }
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
  }
}

enum StillFormat: Int, CaseIterable {
  case heic, png, jpeg
  var name: String { ["HEIC", "PNG", "JPEG"][rawValue] }
  var ext: String { ["heic", "png", "jpg"][rawValue] }
  func encode(_ image: CGImage, hdr: Bool = false) throws -> Data {
    // Preserve extended highlights over a tone-mapped base for SDR viewers.
    if hdr, self == .heic, image.contentHeadroom > 1 {
      let source = CIImage(cgImage: image)
      let base = source.applyingFilter(
        "CIToneMapHeadroom",
        parameters: [
          "inputSourceHeadroom": image.contentHeadroom, "inputTargetHeadroom": 1.0,
        ])
      let options: [CIImageRepresentationOption: Any] = [
        .hdrImage: source,
        CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String):
          0.92,
      ]
      if let space = CGColorSpace(name: CGColorSpace.displayP3),
        let result = CIContext().heifRepresentation(
          of: base, format: .RGBA8,
          colorSpace: space, options: options)
      {
        return result
      }
    }
    let data = NSMutableData()
    let type: UTType = [.heic, .png, .jpeg][rawValue]
    guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
    else { throw Problem("This image format is unavailable.") }
    var settings: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: self == .heic ? 0.80 : 0.88
    ]
    if hdr { settings[kCGImageDestinationEncodeRequest] = kCGImageDestinationEncodeToISOHDR }
    CGImageDestinationAddImage(dest, image, settings as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw Problem("Image encoding failed. Try a different format.")
    }
    return data as Data
  }
}
