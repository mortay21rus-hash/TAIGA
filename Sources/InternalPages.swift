import Foundation
import ImageIO

@MainActor final class InternalPageStyler {
 private weak var model: BrowserModel?
 private let source = Bundle.main.url(forResource: "internal-pages", withExtension: "js")
  .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
 private var pending: Set<BrowserInstance> = []
 private let logo: String? = {
  guard let url = Bundle.main.url(forResource: "AppIconArtwork", withExtension: "png"),
        let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary) else { return nil }
  let data = NSMutableData()
  guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination) else { return nil }
  return "data:image/png;base64," + (data as Data).base64EncodedString()
 }()
 init(model: BrowserModel) { self.model = model }
 func refresh(_ instance: BrowserInstance) {
  guard let model, let tab = model.tabs.first(where: { $0.instance == instance }), tab.live,
        BrowserAddress.internalDisplayURL(tab.url) != nil, let source,
        pending.insert(instance).inserted else { return }
  let address = tab.url, profile = model.profile
  Task { [weak self, weak model] in
   defer { self?.pending.remove(instance) }
   guard let model, model.profile == profile,
         model.tabs.contains(where: { $0.instance == instance && $0.live && $0.url == address }) else { return }
   do {
    let tree = try await model.devtools(instance.id, "Page.getFrameTree")
    guard let frame = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any],
          let id = frame["id"] as? String else { return }
    let world = try await model.devtools(instance.id, "Page.createIsolatedWorld", ["frameId": id, "worldName": "TAIGA Internal Pages"])
    guard let context = world["executionContextId"] as? Int else { return }
    let configuration = String(decoding: try JSONSerialization.data(withJSONObject: ["theme": model.interfaceTheme, "logo": self?.logo ?? "", "language": BrowserUI.english ? "en" : "ru"]), as: UTF8.self)
    _ = try await model.evaluate("(\(source))(\(configuration))", tab: instance.id, contextID: context)
   } catch { /* Navigation may replace an internal document during styling. */ }
  }
 }
 func refreshAll() {
  guard let model else { return }
  for tab in model.tabs where tab.live { refresh(tab.instance) }
 }
}
