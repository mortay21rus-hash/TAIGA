import AppKit
import SwiftUI
import Observation

@MainActor @Observable final class FindController: NSObject, NSWindowDelegate {
 weak var model: BrowserModel?
 private var panel: NSPanel?
 private var instance: BrowserInstance?
 private var pageURL = ""
 var query = ""
 var count = 0
 var ordinal = 0
 var resultLabel: String { query.isEmpty ? "" : count == 0 ? "Не найдено" : ordinal > 0 ? "\(ordinal) из \(count)" : "Найдено: \(count)" }
 init(model: BrowserModel) { self.model = model }
 var isKeyWindow: Bool { panel?.isKeyWindow == true }

 func show() {
  guard let model, let target = model.commandTarget, let parent = model.coordinator?.window else { return }
  if instance != target.instance { close(); query = ""; count = 0; ordinal = 0 }
  instance = target.instance; pageURL = target.url
  if panel == nil {
   let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 46), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
   window.title = BrowserUI.string("Найти на странице"); window.isReleasedWhenClosed = false
   window.delegate = self; window.hidesOnDeactivate = false
   window.contentView = NSHostingView(rootView: FindView(controller: self))
   panel = window
  }
  guard let panel else { return }
  let opening = !panel.isVisible
  panel.appearance = parent.appearance
  panel.setFrameTopLeftPoint(NSPoint(x: parent.frame.maxX - panel.frame.width - 14, y: parent.frame.maxY - model.chromeHeight - 8))
  parent.addChildWindow(panel, ordered: .above)
  panel.makeKeyAndOrderFront(nil)
  if opening { BrowserMotion.present(panel, from: MotionTarget.tools.view) }
 }
 func search(next: Bool = false, forward: Bool = true) {
  guard let model, let instance, model.commandTarget?.instance == instance else { close(); return }
  if query.isEmpty { count = 0; ordinal = 0 }
  TAEngineFind(instance.id, query, forward, next)
 }
 func receive(_ event: [String: Any]) {
  guard !query.isEmpty, let instance, event["tab"] as? String == instance.id, event["generation"] as? String == instance.generation else { return }
  if let value = event["count"] as? Int, value >= 0 { count = value }
  if let value = event["ordinal"] as? Int, value >= 0 { ordinal = value }
 }
 func validate() {
  if let instance, model?.commandTarget?.instance != instance || model?.commandTarget?.url != pageURL { close() }
 }
 func close() {
  if let instance { TAEngineFind(instance.id, "", true, false) }
  instance = nil
  if let panel, panel.isVisible {
   BrowserMotion.dismiss(panel, to: MotionTarget.tools.view)
   panel.parent?.removeChildWindow(panel)
   panel.orderOut(nil)
  }
 }
 func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }
}

private struct FindView: View {
 @Bindable var controller: FindController
 @FocusState private var focused: Bool
 var body: some View {
  HStack(spacing: 8) {
   Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
   TextField("Найти на странице", text: $controller.query).textFieldStyle(.plain).focused($focused)
    .onChange(of: controller.query) { controller.search() }
    .onSubmit { controller.search(next: true) }
   Text(controller.resultLabel).font(.caption).foregroundStyle(.secondary).fixedSize()
   Button { controller.search(next: true, forward: false) } label: { Image(systemName: "chevron.up") }.help("Предыдущее совпадение")
   Button { controller.search(next: true) } label: { Image(systemName: "chevron.down") }.help("Следующее совпадение")
  }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 34)
   .panelSurface(radius: 17).padding(.horizontal, 6).frame(width: 440, height: 46)
   .panelBackground().onAppear { focused = true }.onExitCommand { controller.close() }
 }
}
