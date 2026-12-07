import AppKit
import CoreImage.CIFilterBuiltins

enum PageQRCode {
 static func image(for url: URL) -> CGImage? {
  guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
        url.user == nil, url.password == nil, url.absoluteString.utf8.count <= 2000 else { return nil }
  let filter = CIFilter.qrCodeGenerator()
  filter.message = Data(url.absoluteString.utf8); filter.correctionLevel = "M"
  guard let code = filter.outputImage else { return nil }
  // Four quiet modules on each side keep codes readable on a dark background.
  let bounds = code.extent.insetBy(dx: -4, dy: -4)
  let image = code.composited(over: CIImage(color: .white)).cropped(to: bounds)
  return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(image.transformed(by: .init(scaleX: 8, y: 8)), from: bounds.applying(.init(scaleX: 8, y: 8)))
 }
 static func png(for url: URL) -> Data? { image(for: url).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } }
}
