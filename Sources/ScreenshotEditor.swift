import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class ScreenshotEditor: NSObject, NSWindowDelegate {
 private(set) var window: NSWindow?
 func show(data: Data, title: String, appearance: NSAppearance?) throws {
  guard window?.attachedSheet == nil else { throw BrowserFailure(message: "Заверши сохранение предыдущего скриншота") }
  let image = try ScreenshotImage(data)
  let panel: NSWindow
  if let window { panel = window }
  else {
   panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
   panel.identifier = .init("taiga.screenshot"); panel.title = "Скриншот страницы"
   panel.minSize = NSSize(width: 540, height: 380); panel.isReleasedWhenClosed = false
   panel.delegate = self; window = panel; panel.center()
  }
  panel.appearance = appearance
  panel.contentView = NSHostingView(rootView: ScreenshotEditorView(source: image, title: title, window: panel))
  panel.makeKeyAndOrderFront(nil)
 }
 func windowWillClose(_ notification: Notification) { window = nil }
}

@MainActor private struct ScreenshotEditorView: View {
 let source: ScreenshotImage
 let title: String
 weak var window: NSWindow?
 @State private var selection: ScreenshotRegion?
 @State private var error = ""
 private var region: ScreenshotRegion { selection ?? .full }
 private var pixelSize: String {
  guard let rect = try? region.pixels(width: source.image.width, height: source.image.height) else { return "Выбери область" }
  return "\(Int(rect.width)) × \(Int(rect.height))"
 }
 private func fit(_ available: CGSize) -> CGRect {
  let ratio = min(max(1, available.width - 32) / CGFloat(source.image.width), max(1, available.height - 32) / CGFloat(source.image.height))
  let size = CGSize(width: CGFloat(source.image.width) * ratio, height: CGFloat(source.image.height) * ratio)
  return CGRect(x: (available.width - size.width) / 2, y: (available.height - size.height) / 2, width: size.width, height: size.height)
 }
 private func drawRegion(_ value: ScreenshotRegion, in frame: CGRect) -> CGRect {
  CGRect(x: frame.minX + value.x * frame.width, y: frame.minY + value.y * frame.height, width: value.width * frame.width, height: value.height * frame.height)
 }
 private func drag(_ value: DragGesture.Value, frame: CGRect) {
  guard frame.contains(value.startLocation), frame.width > 0, frame.height > 0 else { return }
  let start = CGPoint(x: min(1, max(0, (value.startLocation.x - frame.minX) / frame.width)), y: min(1, max(0, (value.startLocation.y - frame.minY) / frame.height)))
  let end = CGPoint(x: min(1, max(0, (value.location.x - frame.minX) / frame.width)), y: min(1, max(0, (value.location.y - frame.minY) / frame.height)))
  let next = ScreenshotRegion(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
  if (try? next.pixels(width: source.image.width, height: source.image.height)) != nil { selection = next }
 }
 private func copy() {
  do {
   let data = try source.png(region)
   NSPasteboard.general.clearContents()
   guard NSPasteboard.general.setData(data, forType: .png) else { throw ScreenshotFailure.clipboard }
  } catch { self.error = error.localizedDescription }
 }
 private func save() {
  guard let window, window.attachedSheet == nil else { return }
  do {
   let data = try source.png(region)
   let panel = NSSavePanel(); panel.title = "Сохранить скриншот"; panel.allowedContentTypes = [.png]; panel.canCreateDirectories = true
   let name = String(title.components(separatedBy: .init(charactersIn: "/:\\")).joined(separator: "-").prefix(100))
   panel.nameFieldStringValue = (name.isEmpty ? "Скриншот" : name) + ".png"
   panel.beginSheetModal(for: window) { result in
    guard result == .OK, let url = panel.url else { return }
    do { try data.write(to: url, options: .atomic) }
    catch { self.error = error.localizedDescription }
   }
  } catch { self.error = error.localizedDescription }
 }
 var body: some View {
  VStack(spacing: 0) {
   HStack(spacing: 12) {
    Text("Выдели область на изображении").font(.headline)
    Spacer()
    Text(pixelSize).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
    Button("Сбросить") { selection = nil }.disabled(selection == nil)
   }.padding(16).background(.bar)
   Divider()
   GeometryReader { proxy in
    let frame = fit(proxy.size)
    ZStack(alignment: .topLeading) {
     Color(nsColor: .underPageBackgroundColor)
     Image(decorative: source.image, scale: 1).resizable().interpolation(.high).frame(width: frame.width, height: frame.height).position(x: frame.midX, y: frame.midY)
     if let selection {
      let rect = drawRegion(selection, in: frame)
      Path { path in path.addRect(frame); path.addRect(rect) }.fill(.black.opacity(0.3), style: FillStyle(eoFill: true))
      Rectangle().stroke(.white, lineWidth: 3).overlay { Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])) }
       .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
     }
    }.contentShape(Rectangle()).coordinateSpace(name: "screenshot")
     .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("screenshot")).onChanged { drag($0, frame: frame) })
     .accessibilityLabel("Предпросмотр скриншота. Выдели прямоугольную область перетаскиванием.")
   }
   Divider()
   HStack {
    Button("Закрыть") { window?.performClose(nil) }.keyboardShortcut(.cancelAction)
    Spacer()
    Button("Скопировать", systemImage: "doc.on.doc") { copy() }.keyboardShortcut("c")
    Button("Сохранить PNG…", systemImage: "square.and.arrow.down") { save() }.keyboardShortcut("s").buttonStyle(.borderedProminent)
   }.padding(16).background(.bar)
  }.alert("Скриншот", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("OK") { error = "" } } message: { Text(error) }
 }
}
