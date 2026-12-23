import AppKit
import Observation
import SwiftUI

struct AddressSuggestion: Identifiable, Equatable {
 let title: String
 let url: String
 let tabID: String?
 let bookmark: Bool
 var id: String { tabID ?? url }
 var subtitle: String { tabID != nil ? "Переключиться на вкладку" : URL(string: url)?.host ?? url }
 var symbol: String { tabID != nil ? "square.on.square" : bookmark ? "star" : "clock.arrow.circlepath" }
}

private final class AddressSuggestionsPanel: NSPanel {
 override var canBecomeKey: Bool { false }
 override var canBecomeMain: Bool { false }
}

@MainActor @Observable final class AddressSuggestionsController {
 @ObservationIgnored private weak var model: BrowserModel?
 @ObservationIgnored private weak var anchor: AddressSuggestionsAnchor.AnchorView?
 @ObservationIgnored private var panel: NSPanel?
 @ObservationIgnored private var queryTask: Task<Void, Never>?
 var rows: [AddressSuggestion] = []
 var selection = -1
 var selected: AddressSuggestion? { rows.indices.contains(selection) ? rows[selection] : nil }
 var isVisible: Bool { panel?.isVisible == true }
 init(model: BrowserModel) { self.model = model }
 func setAnchor(_ view: AddressSuggestionsAnchor.AnchorView) { anchor = view; position() }
 func update(_ text: String) {
  let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !needle.isEmpty, let model, model.preferences.localSuggestions else { dismiss(); return }
  queryTask?.cancel()
  queryTask = nil
  let profile = model.profile, generation = model.engineControlGeneration
  let tabs = model.allOrdered.filter { !$0.isNewTab }.map { AddressSuggestion(title: $0.title, url: $0.url, tabID: $0.id, bookmark: false) }
  let bookmarks = model.bookmarks.map { AddressSuggestion(title: $0.title, url: $0.url, tabID: nil, bookmark: true) }
  func matches(_ item: AddressSuggestion) -> Bool {
   (item.title + " " + item.url).localizedCaseInsensitiveContains(needle)
  }
  let local = tabs.filter(matches) + model.savedAddressSuggestions(needle) + bookmarks.filter(matches)
  replace(local)
  guard !AppConfiguration.isPrivate, needle.utf8.count <= 4096 else { return }
  queryTask = Task { [weak self, weak model] in
   defer { if !Task.isCancelled { self?.queryTask = nil } }
   do {
    try await Task.sleep(for: .milliseconds(180))
    guard let model else { return }
    let history = try await model.historySearch.search(needle, limit: 8)
    try Task.checkCancellation()
    guard model.profile == profile, model.engineControlGeneration == generation else { return }
    self?.replace(local + history.map { AddressSuggestion(title: $0.title, url: $0.url, tabID: nil, bookmark: false) })
   } catch { /* Local tab/bookmark suggestions stay usable during navigation. */ }
  }
 }
 func handle(_ event: NSEvent) -> Bool {
  guard isVisible || queryTask != nil, let anchor, let window = anchor.window,
        let endEditing = anchor.endEditing else { return false }
  if event.type == .keyDown {
   guard isVisible, (event.window ?? NSApp.keyWindow) === window, event.keyCode == 53,
         event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
         (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
   endEditing(true)
   return true
  }
  if let panel, event.window === panel { return false }
  if event.window !== window || !anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
   endEditing(false)
  }
  return false
 }
 private func replace(_ values: [AddressSuggestion]) {
  var seen: Set<String> = []
  let previous = selected?.id
  rows = values.filter { item in
   guard let url = BrowserAddress.suggestionURL(item.url), url.user == nil, url.password == nil else { return false }
   var key = URLComponents(url: url, resolvingAgainstBaseURL: false)
   if key?.path.isEmpty == true { key?.path = "/" }
   return seen.insert(key?.string ?? item.url).inserted
  }.prefix(8).map { $0 }
  selection = previous.flatMap { id in rows.firstIndex(where: { $0.id == id }) } ?? -1
  if rows.isEmpty { hide() } else { show() }
 }
 func move(_ amount: Int) {
  guard !rows.isEmpty else { return }
  selection = selection < 0 ? (amount > 0 ? 0 : rows.count - 1) : (selection + amount + rows.count) % rows.count
  show()
 }
 func accept(_ text: String, item: AddressSuggestion? = nil) {
  let choice = item ?? selected
  dismiss()
  guard let model else { return }
  if let id = choice?.tabID, model.tabs.contains(where: { $0.id == id }) { model.select(id) }
  else { model.navigate(choice?.url ?? text); model.select(model.selected) }
 }
 func cancel() { dismiss(); if let model { model.select(model.selected) } }
 private func hide() {
  guard let panel, panel.isVisible else { return }
  BrowserMotion.dismiss(panel, to: anchor)
  panel.orderOut(nil)
 }
 func dismiss() {
  hide()
  queryTask?.cancel(); queryTask = nil; rows = []; selection = -1
  if let panel { panel.parent?.removeChildWindow(panel); panel.contentView = nil; panel.close() }
  panel = nil
 }
 private func show() {
  guard let anchor, !anchor.isHiddenOrHasHiddenAncestor, let parent = anchor.window, parent.isKeyWindow else { return }
  if panel == nil {
   let value = AddressSuggestionsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
   value.isOpaque = false; value.backgroundColor = .clear; value.hasShadow = true
   value.hidesOnDeactivate = true; value.level = .floating; value.isReleasedWhenClosed = false
   let effect = NSVisualEffectView(); effect.material = .popover; effect.blendingMode = .behindWindow; effect.state = .active
   effect.wantsLayer = true; effect.layer?.cornerRadius = 12; effect.layer?.masksToBounds = true
   let host = NSHostingView(rootView: AddressSuggestionsView(controller: self)); host.translatesAutoresizingMaskIntoConstraints = false
   effect.addSubview(host)
   NSLayoutConstraint.activate([host.leadingAnchor.constraint(equalTo: effect.leadingAnchor), host.trailingAnchor.constraint(equalTo: effect.trailingAnchor), host.topAnchor.constraint(equalTo: effect.topAnchor), host.bottomAnchor.constraint(equalTo: effect.bottomAnchor)])
   value.contentView = effect; panel = value
  }
  guard let panel else { return }
  let opening = !panel.isVisible
  panel.appearance = parent.appearance
  if panel.parent !== parent { panel.parent?.removeChildWindow(panel); parent.addChildWindow(panel, ordered: .above) }
  position(); panel.orderFront(nil)
  if opening { BrowserMotion.present(panel, from: anchor) }
 }
 private func position() {
  guard let anchor, let window = anchor.window, let panel else { return }
  let bounds = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
  let height = CGFloat(rows.count * 46 + 34)
  let screen = window.screen?.visibleFrame ?? window.frame
  let width = min(max(280, bounds.width), screen.width - 16)
  panel.setFrame(NSRect(x: min(max(screen.minX + 8, bounds.minX), screen.maxX - width - 8), y: max(screen.minY + 8, bounds.minY - height - 5), width: width, height: height), display: true)
 }
}

private struct AddressSuggestionsView: View {
 @Bindable var controller: AddressSuggestionsController
 var body: some View {
  VStack(spacing: 0) {
   ForEach(Array(controller.rows.enumerated()), id: \.element.id) { index, row in
    Button { controller.accept(row.url, item: row) } label: {
     HStack(spacing: 10) {
      Image(systemName: row.symbol).frame(width: 22).foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 3) { Text(row.title).font(.system(size: 12)).lineLimit(1); Text(row.subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
      Spacer(minLength: 4)
      if controller.selection == index { Image(systemName: "return").font(.system(size: 11)).foregroundStyle(.secondary) }
     }.padding(.horizontal, 12).frame(height: 42).contentShape(.rect)
    }.buttonStyle(.plain).background(controller.selection == index ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 7)).padding(.horizontal, 4).padding(.vertical, 2)
   }
   HStack { Text("↑↓ Выбрать"); Spacer(); Text("↵ Открыть") }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 14).frame(height: 34)
  }
 }
}

struct AddressSuggestionsAnchor: NSViewRepresentable {
 let controller: AddressSuggestionsController
 let endEditing: (Bool) -> Void
 final class AnchorView: NSView {
  weak var controller: AddressSuggestionsController?
  var endEditing: ((Bool) -> Void)?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); controller?.setAnchor(self) }
  override func layout() { super.layout(); controller?.setAnchor(self) }
 }
 func makeNSView(context: Context) -> AnchorView { AnchorView() }
 func updateNSView(_ view: AnchorView, context: Context) {
  view.controller = controller
  view.endEditing = endEditing
  controller.setAnchor(view)
 }
}
