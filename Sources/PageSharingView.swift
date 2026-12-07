import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension BrowserModel {
 var sharePageURL: URL? {
  guard let value = current?.url, let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
        url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
  return url
 }
 func copyPageLink(_ url: URL) { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([url as NSURL]); status = "Ссылка скопирована" }
 func savePageQRCode(_ url: URL) {
  guard let window = coordinator?.window, window.attachedSheet == nil, let data = PageQRCode.png(for: url) else { return }
  let panel = NSSavePanel(); panel.title = "Сохранить QR-код"; panel.allowedContentTypes = [.png]
  panel.nameFieldStringValue = "QR-\(url.host ?? "TAIGA").png"; panel.canCreateDirectories = true
  panel.beginSheetModal(for: window) { [weak self] response in
   guard response == .OK, let file = panel.url else { return }
   do { try data.write(to: file, options: .atomic); self?.status = "Сохранено: \(file.lastPathComponent)" }
   catch { self?.status = error.localizedDescription }
  }
 }
}

struct PageQRCodeView: View {
 let model: BrowserModel
 let url: URL
 @State private var code: NSImage?
 var body: some View {
  VStack(spacing: 14) {
   Text("Открыть на телефоне").font(.headline)
   if let code {
    Image(nsImage: code).interpolation(.none).resizable().scaledToFit().frame(width: 220, height: 220)
     .background(.white, in: .rect(cornerRadius: 10)).accessibilityLabel("QR-код страницы \(url.host ?? "")")
   } else { ContentUnavailableView("Ссылка слишком длинная", systemImage: "link", description: Text("Скопируй её или используй меню «Поделиться».")) }
   Text(url.host ?? url.absoluteString).font(.subheadline).textSelection(.enabled).lineLimit(2)
   HStack {
    Button("Скопировать ссылку") { model.copyPageLink(url) }
    Button("Сохранить код…") { model.savePageQRCode(url) }.disabled(code == nil)
   }.controlSize(.small)
  }.padding(20).frame(width: 300)
   .task(id: url) { code = PageQRCode.image(for: url).map { NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width), height: CGFloat($0.height))) } }
 }
}
