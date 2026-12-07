import Foundation
import CoreGraphics
@main struct StartClockContrastTests {
 static func main() {
  func image(_ white: CGFloat) -> CGImage {
   let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
   context.setFillColor(CGColor(gray: white, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 16)); return context.makeImage()!
  }
  func check(_ value: Bool, _ label: String) { guard value else { fatalError("FAIL \(label)") }; print("PASS \(label)") }
  check(WallpaperImage.clockNeedsDarkInk(image(0.96), shade: 0.16), "bright wallpaper selects readable dark glass digits")
  check(!WallpaperImage.clockNeedsDarkInk(image(0.04), shade: 0.16), "dark wallpaper keeps bright glass digits")
  check(!WallpaperImage.clockNeedsDarkInk(image(1), shade: 0.55), "wallpaper shade participates in text contrast")
  check(!WallpaperImage.clockNeedsDarkInk(nil, shade: 0.16), "missing wallpaper has a stable contrast fallback")
 }
}
