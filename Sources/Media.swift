import AVFoundation
import AppKit
import CoreImage
import UniformTypeIdentifiers
import VideoToolbox

struct Problem: LocalizedError {
  var errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

enum StillFormat: Int, CaseIterable {
  case heic, png, jpeg
  var name: String { ["HEIC", "PNG", "JPEG"][rawValue] }
  var ext: String { ["heic", "png", "jpg"][rawValue] }
  func encode(_ image: CGImage, hdr: Bool = false, sdrBase: CGImage? = nil) throws -> Data {
    // Preserve extended highlights over the matching SDR exposure.
    if hdr, self == .heic, image.contentHeadroom > 1 {
      let source = CIImage(cgImage: image)
      let base: CIImage
      if let sdrBase, sdrBase.contentHeadroom <= 1,
        sdrBase.width == image.width, sdrBase.height == image.height
      {
        base = CIImage(cgImage: sdrBase)
      } else {
        base = source.applyingFilter(
          "CIToneMapHeadroom",
          parameters: [
            "inputSourceHeadroom": image.contentHeadroom, "inputTargetHeadroom": 1.0,
          ])
      }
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
