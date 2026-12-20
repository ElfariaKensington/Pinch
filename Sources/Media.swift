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
    if hdr, self == .png, image.contentHeadroom > 1,
      let space = CGColorSpace(name: CGColorSpace.itur_2100_PQ),
      let result = CIContext().pngRepresentation(
        of: CIImage(cgImage: image), format: .RGBA16,
        colorSpace: space, options: [:])
    {
      return result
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

  static func pasteboardPayloads(image: CGImage, hdr: Bool, sdrBase: CGImage? = nil) -> (
    heic: Data, png: Data?
  )? {
    guard hdr, image.contentHeadroom > 1,
      let heic = try? StillFormat.heic.encode(image, hdr: true, sdrBase: sdrBase)
    else { return nil }
    let png = try? StillFormat.png.encode(image, hdr: true)
    return (heic, png)
  }

  @MainActor static func pasteboardItem(heic: Data, png: Data?, fallback: CGImage) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    item.setData(heic, forType: NSPasteboard.PasteboardType(UTType.heic.identifier))
    if let png {
      item.setData(png, forType: .png)
    } else if let tiff = NSImage(cgImage: fallback, size: .zero).tiffRepresentation {
      item.setData(tiff, forType: .tiff)
    }
    return item
  }

  @MainActor static func pasteboardItem(url: URL, fallback: NSImage) -> NSPasteboardItem? {
    guard url.pathExtension.lowercased() == "heic", let heic = try? Data(contentsOf: url)
    else { return nil }
    let item = NSPasteboardItem()
    item.setData(heic, forType: NSPasteboard.PasteboardType(UTType.heic.identifier))
    if let source = CGImageSourceCreateWithData(heic as CFData, nil),
      let hdrCG = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary),
      let png = try? StillFormat.png.encode(hdrCG, hdr: hdrCG.contentHeadroom > 1)
    {
      item.setData(png, forType: .png)
    } else if let tiff = fallback.tiffRepresentation {
      item.setData(tiff, forType: .tiff)
    }
    return item
  }
}
