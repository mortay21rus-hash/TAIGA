import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum PageCaptureKind { case visible, fullPage, archive, pdf }

extension BrowserModel {
 var canUsePageTools: Bool { current?.live == true && current?.isNewTab == false && !isTransitioning && !closing }
 func captureRegion() {
  guard let tab = current, canUsePageTools else { return }
  let instance = tab.instance, owner = profile, address = tab.url
  Task {
   do {
    let data = try await pageCaptureData(instance, kind: .visible)
    guard profile == owner, current?.instance == instance, current?.url == address, !closing else { return }
    try coordinator?.screenshotEditor.show(data: data, title: tab.title, parent: coordinator?.window)
   } catch { status = error.localizedDescription }
  }
 }
 func capturePage(_ kind: PageCaptureKind) {
  guard let tab = current, canUsePageTools, let window = coordinator?.window, window.attachedSheet == nil else { return }
  let instance = tab.instance, owner = profile, address = tab.url
  let title = String(tab.title.components(separatedBy: .init(charactersIn: "/:\\")).joined(separator: "-").prefix(100))
  Task {
   do {
    let data = try await pageCaptureData(instance, kind: kind)
    guard profile == owner, tabs.contains(where: { $0.instance == instance && $0.url == address }), !closing else { return }
    let panel = NSSavePanel()
    panel.title = [.archive, .pdf].contains(kind) ? "Сохранить страницу" : "Сохранить скриншот"
    let type: UTType = kind == .pdf ? .pdf : kind == .archive ? UTType(filenameExtension: "mhtml") ?? .data : .png
    panel.allowedContentTypes = [type]
    panel.nameFieldStringValue = (title.isEmpty ? "Страница" : title) + (kind == .pdf ? ".pdf" : kind == .archive ? ".mhtml" : ".png")
    panel.canCreateDirectories = true
    let result: NSApplication.ModalResponse = await withCheckedContinuation { continuation in panel.beginSheetModal(for: window) { continuation.resume(returning: $0) } }
    guard result == .OK, let url = panel.url else { return }
    try data.write(to: url, options: .atomic)
    status = "Сохранено: \(url.lastPathComponent)"
   } catch { status = error.localizedDescription }
  }
 }
 func toggleReader() {
  guard let tab = current, canUsePageTools else { return }
  let instance = tab.instance
  Task {
   do {
    let result = try await readerCommand(instance, preferences: readerPreferences(), updateOnly: false)
    guard current?.instance == instance else { return }
    status = result["active"] as? Bool == true ? "Режим чтения" : "Обычный вид страницы"
   } catch is CancellationError { }
   catch { status = error.localizedDescription }
  }
 }
 func readerCommand(_ instance: BrowserInstance, preferences value: ReaderPreferences, updateOnly: Bool) async throws -> [String: Any] {
  let owner = profile, generation = engineControlGeneration
  func valid() -> Bool { profile == owner && engineControlGeneration == generation && liveInstances.contains(instance) && !isTransitioning && !closing }
  guard valid(), let library = Bundle.main.url(forResource: "readability", withExtension: "js"),
   let view = Bundle.main.url(forResource: "reader-view", withExtension: "js") else { throw CancellationError() }
  let tree = try await devtools(instance.id, "Page.getFrameTree")
  guard valid(), let frame = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any], let id = frame["id"] as? String else { throw CancellationError() }
  let world = try await devtools(instance.id, "Page.createIsolatedWorld", ["frameId": id, "worldName": "TAIGA Reader"])
  guard valid(), let context = world["executionContextId"] as? Int else { throw CancellationError() }
  let reader = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
  let config = String(decoding: try JSONSerialization.data(withJSONObject: ["theme": interfaceTheme, "reader": reader, "updateOnly": updateOnly]), as: UTF8.self)
  let prelude = updateOnly ? "" : try String(contentsOf: library, encoding: .utf8)
  let expression = "(() => {\n" + prelude + "\n return (" + (try String(contentsOf: view, encoding: .utf8)) + ")(\(config)); })()"
  let result = try await evaluate(expression, tab: instance.id, contextID: context, userGesture: true) as? [String: Any]
  guard valid() else { throw CancellationError() }
  return result ?? [:]
 }
 func pageCaptureData(_ instance: BrowserInstance, kind: PageCaptureKind) async throws -> Data {
  guard liveInstances.contains(instance) else { throw BrowserFailure(message: "Страница закрыта") }
  if kind == .pdf {
   let result = try await devtools(instance.id, "Page.printToPDF", ["printBackground": true, "preferCSSPageSize": true,
    "paperWidth": 8.2677165, "paperHeight": 11.6929134, "generateTaggedPDF": true], timeout: 45)
   guard let encoded = result["data"] as? String, let data = Data(base64Encoded: encoded), data.starts(with: Data("%PDF-".utf8)) else {
    throw BrowserFailure(message: "Не удалось создать PDF")
   }
   return data
  }
  if kind == .archive {
   let result = try await devtools(instance.id, "Page.captureSnapshot", ["format": "mhtml"])
   guard let text = result["data"] as? String else { throw BrowserFailure(message: "Не удалось сохранить страницу") }
   return Data(text.utf8)
  }
  var options: [String: Any] = ["format": "png", "fromSurface": true, "captureBeyondViewport": kind == .fullPage]
  if kind == .fullPage {
   let metrics = try await devtools(instance.id, "Page.getLayoutMetrics")
   guard let size = metrics["cssContentSize"] as? [String: Any],
         let width = size["width"] as? Double, let height = size["height"] as? Double,
         width > 0, height > 0, width <= 16384, height <= 50000, width * height <= 40_000_000 else {
    throw BrowserFailure(message: "Страница слишком большая для одного изображения. Сохрани видимую область или страницу в файл.")
   }
   let ratio = max(1, try await evaluate("window.devicePixelRatio", tab: instance.id) as? Double ?? 1)
   guard width * height * ratio * ratio <= 40_000_000 else { throw BrowserFailure(message: "Для этой длинной страницы лучше сохранить файл MHTML или видимую область.") }
   options["clip"] = ["x": 0, "y": 0, "width": width, "height": height, "scale": 1]
  }
  let result = try await devtools(instance.id, "Page.captureScreenshot", options)
  guard let encoded = result["data"] as? String, let data = Data(base64Encoded: encoded) else { throw BrowserFailure(message: "Не удалось создать скриншот") }
  return data
 }
 func togglePictureInPicture() {
  guard let tab = current, canUsePageTools else { return }
  let instance = tab.instance
  Task {
   do {
    let tree = try await devtools(instance.id, "Page.getFrameTree")
    var frames: [String] = []
    func visit(_ node: [String: Any]) {
     if let frame = node["frame"] as? [String: Any], let id = frame["id"] as? String { frames.append(id) }
     for child in node["childFrames"] as? [[String: Any]] ?? [] { visit(child) }
    }
    if let root = tree["frameTree"] as? [String: Any] { visit(root) }
    var failure: String?
    for frame in frames.prefix(64) {
     guard liveInstances.contains(instance) else { return }
     do {
      let world = try await devtools(instance.id, "Page.createIsolatedWorld", ["frameId": frame, "worldName": "TAIGA Video Window"])
      guard let context = world["executionContextId"] as? Int else { continue }
      let value = try await evaluate("""
       (async () => {
        if (document.pictureInPictureElement) { await document.exitPictureInPicture(); return 'closed'; }
        const videos = [...document.querySelectorAll('video')].filter(v => v.readyState > 0 && v.videoWidth > 0 && !v.disablePictureInPicture);
        videos.sort((a,b) => Number(!b.paused)-Number(!a.paused) || b.clientWidth*b.clientHeight-a.clientWidth*a.clientHeight);
        if (!videos.length) return null;
        if (!document.pictureInPictureEnabled) throw new Error('Сайт не разрешает видео в отдельном окне');
        await videos[0].requestPictureInPicture(); return 'opened';
       })()
       """, tab: instance.id, contextID: context, userGesture: true)
      if let result = value as? String { status = result == "opened" ? "Видео открыто в отдельном окне" : "Видео возвращено на страницу"; return }
     } catch { failure = error.localizedDescription }
    }
    status = failure ?? "На странице нет готового видео. Сначала запусти воспроизведение."
   } catch { status = error.localizedDescription }
  }
 }
}

struct PageActionsMenu: View {
 @Environment(\.browserSymbolColor) private var symbolColor
 @Bindable var model: BrowserModel
 @State private var showingQRCode = false
 @State private var showingSpeech = false
 @State private var showingReaderPreferences = false
 var body: some View {
  SpringMenu(width: 286) { closeMenu in
   Button("Найти на странице…", systemImage: "magnifyingglass") { closeMenu(); model.coordinator?.findAction() }
   Button("История этой вкладки…", systemImage: "clock.arrow.circlepath") { closeMenu(); model.showTabHistory() }
   ControlGroup {
    Button("Уменьшить", systemImage: "minus.magnifyingglass") { closeMenu(); model.action(8) }
    Button("100%") { closeMenu(); model.action(9) }
    Button("Увеличить", systemImage: "plus.magnifyingglass") { closeMenu(); model.action(7) }
   }
   Divider()
   SpringMenu(width: 226) { closeSubmenu in
    Button("Выделенная область…") { closeSubmenu(); closeMenu(); model.captureRegion() }
    Button("Видимая область") { closeSubmenu(); closeMenu(); model.capturePage(.visible) }
    Button("Вся страница") { closeSubmenu(); closeMenu(); model.capturePage(.fullPage) }
   } label: {
    HStack { Label("Скриншот", systemImage: "camera"); Spacer(); Image(systemName: "chevron.right").font(.caption) }
     .padding(.horizontal, 10).frame(height: 26)
   }
   Button(model.recognizingPageText ? "Распознаём текст…" : "Скопировать текст с экрана", systemImage: "text.viewfinder") { closeMenu(); model.copyVisiblePageText() }.disabled(model.recognizingPageText)
   Button("Сохранить страницу…", systemImage: "square.and.arrow.down") { closeMenu(); model.capturePage(.archive) }
   Button("Сохранить как PDF…", systemImage: "doc.richtext") { closeMenu(); model.capturePage(.pdf) }
   Button("Печать…", systemImage: "printer") { closeMenu(); model.action(5) }
   Button("Видео в отдельном окне", systemImage: "pip") { closeMenu(); model.togglePictureInPicture() }
   Button("Режим чтения", systemImage: "text.book.closed") { closeMenu(); model.toggleReader() }
   Button("Настроить режим чтения…", systemImage: "textformat.size") { closeMenu(); showingReaderPreferences = true }
   Button("Озвучить страницу…", systemImage: "speaker.wave.2") { closeMenu(); showingSpeech = true }
   if let url = model.sharePageURL {
    Divider()
    ShareLink(item: url) { Label("Поделиться страницей…", systemImage: "square.and.arrow.up") }
    Button("Скопировать ссылку", systemImage: "link") { closeMenu(); model.copyPageLink(url) }
    Button("Открыть в инкогнито", systemImage: "eye.slash") { closeMenu(); model.coordinator?.openPrivateURL(url.absoluteString) }
    Button("QR-код страницы", systemImage: "qrcode") { closeMenu(); showingQRCode = true }
   }
   Divider()
   Button("Исходный код страницы", systemImage: "doc.text") { closeMenu(); model.showPageSource() }
   Button("Инструменты разработчика", systemImage: "curlybraces") { closeMenu(); model.action(4) }
   Button("Диспетчер задач", systemImage: "chart.bar") { closeMenu(); model.coordinator?.taskManager.show() }
  } label: { Image(systemName: "ellipsis.circle").foregroundStyle(symbolColor).font(.system(size: 17)).frame(width: 30, height: 30) }
   .fixedSize().accessibilityIdentifier("toolbar.tools").motionTarget(.tools).help("Действия со страницей").accessibilityLabel("Действия со страницей")
   .disabled(!model.canUsePageTools)
   .springPopover(isPresented: $showingQRCode) { if let url = model.sharePageURL { PageQRCodeView(model: model, url: url) } }
   .springPopover(isPresented: $showingSpeech) { if let coordinator = model.coordinator { PageSpeechView(controller: coordinator.speechController) } }
   .springPopover(isPresented: $showingReaderPreferences) { ReaderPreferencesPopover(model: model) }
   .onChange(of: model.current?.url) { showingQRCode = false; showingSpeech = false; showingReaderPreferences = false; model.tabHistoryPopoverOpen = false }
   .onChange(of: model.selected) { showingQRCode = false; showingSpeech = false; showingReaderPreferences = false }
   .onChange(of: model.profile) { showingQRCode = false; showingSpeech = false; showingReaderPreferences = false }
 }
}
