import Foundation
import ImageIO

// Shared bounded bitmap normalization; no AppKit model or network dependency.
enum FaviconImage {
 static func isCachedPNG(_ data: Data) -> Bool {
  guard (33...65_536).contains(data.count) else { return false }
  let header = Array(data.prefix(24))
  // Verify the PNG signature, IHDR and dimensions before creating an NSImage.
  guard header.prefix(16).elementsEqual([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]) else { return false }
  return header[16..<19].allSatisfy { $0 == 0 } && (1...64).contains(header[19])
   && header[20..<23].allSatisfy { $0 == 0 } && (1...64).contains(header[23])
 }
 static func png(_ data: Data, maximumSourceDimension: Int = 4096) -> Data? {
  guard data.count <= 262_144, let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
        CGImageSourceGetCount(source) <= 16, let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? NSNumber, let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
        width.intValue > 0, height.intValue > 0, width.intValue <= maximumSourceDimension, height.intValue <= maximumSourceDimension,
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary) else { return nil }
  let bytes = NSMutableData()
  guard let destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else { return nil }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination), bytes.length <= 65_536 else { return nil }; return bytes as Data
 }
}
