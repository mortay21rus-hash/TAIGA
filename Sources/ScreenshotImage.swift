import AppKit
import ImageIO

enum ScreenshotFailure: LocalizedError {
 case image, region, encoding, clipboard
 var errorDescription: String? {
  switch self {
  case .image: "Не удалось открыть изображение страницы"
  case .region: "Выбери область внутри изображения"
  case .encoding: "Не удалось сохранить изображение"
  case .clipboard: "Не удалось скопировать изображение"
  }
 }
}

struct ScreenshotRegion: Codable, Equatable, Sendable {
 let x: Double
 let y: Double
 let width: Double
 let height: Double
 static let full = Self(x: 0, y: 0, width: 1, height: 1)
 func pixels(width imageWidth: Int, height imageHeight: Int) throws -> CGRect {
  guard [x, y, width, height].allSatisfy(\.isFinite), x >= 0, y >= 0, width > 0, height > 0,
   x + width <= 1.00000001, y + height <= 1.00000001 else { throw ScreenshotFailure.region }
  let left = floor(x * Double(imageWidth)), top = floor(y * Double(imageHeight))
  let right = min(Double(imageWidth), ceil((x + width) * Double(imageWidth)))
  let bottom = min(Double(imageHeight), ceil((y + height) * Double(imageHeight)))
  guard right > left, bottom > top else { throw ScreenshotFailure.region }
  return CGRect(x: left, y: top, width: right - left, height: bottom - top)
 }
}

struct ScreenshotImage {
 let image: CGImage
 init(_ data: Data) throws {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
   let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
   let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
   width > 0, height > 0, width <= 16384, height <= 50000, width * height <= 40_000_000,
   let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ScreenshotFailure.image }
  self.image = image
 }
 func crop(_ region: ScreenshotRegion = .full) throws -> CGImage {
  let rect = try region.pixels(width: image.width, height: image.height)
  guard let cropped = image.cropping(to: rect) else { throw ScreenshotFailure.region }
  return cropped
 }
 func png(_ region: ScreenshotRegion = .full) throws -> Data {
  guard let data = NSBitmapImageRep(cgImage: try crop(region)).representation(using: .png, properties: [:]) else { throw ScreenshotFailure.encoding }
  return data
 }
}
