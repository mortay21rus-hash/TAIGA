import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BookmarkExportButton: View {
 @Bindable var model: BrowserModel
 @State private var busy = false
 @State private var error = ""
 private func save(_ format: BookmarkExportFormat) {
  guard !busy, let window = model.coordinator?.window, window.attachedSheet == nil else { return }
  let library = model.bookmarkLibrary, profile = model.profile, title = "Закладки TAIGA - \(model.profileTitle)"
  busy = true; error = ""
  Task {
   defer { busy = false }
   do {
    let data = try await Task.detached(priority: .userInitiated) { try BookmarkInterchange.export(library, format: format, title: title) }.value
    guard model.profile == profile, model.bookmarkLibrary == library, !model.closing, !model.isTransitioning else {
     throw BrowserFailure(message: "Закладки изменились. Повтори экспорт для текущего профиля.")
    }
    let panel = NSSavePanel(); panel.title = BrowserUI.string("Экспорт закладок")
    panel.allowedContentTypes = [format == .html ? .html : .json]
    panel.nameFieldStringValue = title + (format == .html ? ".html" : ".json"); panel.canCreateDirectories = true
    let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in panel.beginSheetModal(for: window) { continuation.resume(returning: $0) } }
    guard response == .OK, let file = panel.url else { return }
    try data.write(to: file, options: .atomic)
    model.status = "Экспортировано закладок: \(library.bookmarks.count), папок: \(library.folders.count)"
   } catch { self.error = error.localizedDescription }
  }
 }
 var body: some View {
  HStack(spacing: 6) {
   SpringMenu(width: 278) { closeMenu in
    Button("Для других браузеров (HTML)…") { closeMenu(); save(.html) }
    Button("Копия закладок TAIGA…") { closeMenu(); save(.taiga) }
   } label: { Label("Экспорт", systemImage: "square.and.arrow.up") }
    .disabled(busy || model.bookmarkStoreError != nil || model.isTransitioning)
   if busy { ProgressView().controlSize(.small) }
  }.alert("Экспорт закладок", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
   Button("OK") { error = "" }
  } message: { Text(error) }
 }
}
