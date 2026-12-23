import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Decode a bounded thumbnail off the main actor instead of a full camera image.
enum WallpaperImage {
 static func url(named name: String) -> URL? {
  Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Wallpapers")
 }

 static func thumbnail(named name: String) -> CGImage? {
  guard let url = url(named: name), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
  return CGImageSourceCreateThumbnailAtIndex(source, 0, [
   kCGImageSourceCreateThumbnailFromImageAlways: true,
   kCGImageSourceThumbnailMaxPixelSize: 360,
   kCGImageSourceShouldCacheImmediately: true
  ] as CFDictionary)
 }

 static func prepare(_ url: URL) throws -> Data {
  guard url.isFileURL, let size = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]).fileSize,
   size > 0, size <= 30_000_000 else { throw PreferencesError(message: "Выбери локальное изображение до 30 МБ") }
  let sourceData = try Data(contentsOf: url, options: .mappedIfSafe)
  guard sourceData.count <= 30_000_000, let source = CGImageSourceCreateWithData(sourceData as CFData, nil),
   let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary) else { throw PreferencesError(message: "Не удалось открыть изображение фона") }
  let data = NSMutableData()
  guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw PreferencesError(message: "Не удалось подготовить фон") }
  CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
  guard CGImageDestinationFinalize(destination) else { throw PreferencesError(message: "Не удалось сохранить изображение фона") }
  return data as Data
 }
 static func clockNeedsDarkInk(_ image: CGImage?, shade: Double) -> Bool {
  guard let image else { return false }
  let area = CGRect(x: CGFloat(image.width) * 0.25, y: CGFloat(image.height) * 0.15, width: CGFloat(image.width) * 0.5, height: CGFloat(image.height) * 0.35)
  let sample = image.cropping(to: area) ?? image
  var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
  let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
   guard let context = CGContext(data: bytes.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
   context.interpolationQuality = .medium
   context.draw(sample, in: CGRect(x: 0, y: 0, width: 8, height: 8))
   return true
  }
  guard drawn else { return false }
  let brightness = stride(from: 0, to: pixels.count, by: 4).reduce(0.0) { value, index in
   value + 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
  } / (64 * 255)
  let darkness = shade.isFinite ? min(0.55, max(0, shade)) : 0.16
  return brightness * (1 - darkness) > 0.55
 }

}
