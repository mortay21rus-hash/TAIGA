import SwiftUI
import AppKit

struct BookmarkImportButton: View {
 @Bindable var model: BrowserModel
 @State private var preview: BookmarkImportPreview?
 @State private var reading: Task<Void, Never>?
 @State private var generation = UUID()
 @State private var busy = false
 @State private var error = ""
 private func cancel() { generation = UUID(); reading?.cancel(); reading = nil; busy = false }
 private func prepare(_ source: URL) {
  cancel(); error = ""; busy = true; let request = generation
  reading = Task {
   do {
    let prepared = try await model.previewBookmarkImport(source)
    guard request == generation else { return }; preview = prepared
   } catch is CancellationError { }
   catch { if request == generation { self.error = error.localizedDescription } }
   if request == generation { busy = false; reading = nil }
  }
 }
 private func chooseFile() {
  guard let window = model.coordinator?.bookmarksWindow else { return }
  let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
  panel.title = "Импорт закладок"; panel.message = "Выбери экспорт HTML, копию закладок TAIGA или файл Bookmarks. Сначала откроется предварительный просмотр."
  panel.beginSheetModal(for: window) { response in if response == .OK, let source = panel.url { prepare(source) } }
 }
 var body: some View {
  HStack(spacing: 8) {
   if busy {
    ProgressView().controlSize(.small)
    Button("Отмена") { cancel() }
   } else {
    Menu {
     Button("Из Яндекс Браузера…") { prepare(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Yandex/YandexBrowser/Default/Bookmarks")) }
     Button("Из файла…") { chooseFile() }
    } label: { Label("Импорт", systemImage: "square.and.arrow.down") }
     .disabled(model.bookmarkStoreError != nil)
   }
  }.sheet(item: $preview) { BookmarkImportSheet(model: model, preview: $0) }
   .alert("Импорт закладок", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("OK") { error = "" } } message: { Text(error) }
   .onChange(of: model.profile) { cancel(); preview = nil }
   .onDisappear { cancel() }
 }
}
private struct BookmarkImportSheet: View {
 @Bindable var model: BrowserModel
 let preview: BookmarkImportPreview
 @Environment(\.dismiss) private var dismiss
 @State private var error = ""
 @State private var dialogID = UUID()
 var body: some View {
  VStack(alignment: .leading, spacing: 16) {
   Text("Импорт закладок").font(.headline)
   Text(preview.source.path).font(.caption).foregroundStyle(.secondary).lineLimit(3)
   Text("Профиль: \(BrowserModel.profiles.first { $0.0 == preview.profile }?.1 ?? preview.profile)")
   Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
    GridRow { Text("Закладок в источнике"); Text("\(preview.imported.bookmarks.count)") }
    GridRow { Text("Папок, включая пустые"); Text("\(preview.imported.folders.count)") }
    GridRow { Text("Добавится закладок"); Text("\(preview.addedBookmarks)") }
    GridRow { Text("Обновится закладок"); Text("\(preview.updatedBookmarks)") }
    GridRow { Text("Добавится папок"); Text("\(preview.addedFolders)") }
    GridRow { Text("Обновится папок"); Text("\(preview.updatedFolders)") }
    if preview.duplicateBookmarks > 0 { GridRow { Text("Объединится повторов закладок"); Text("\(preview.duplicateBookmarks)") } }
    if preview.duplicateFolders > 0 { GridRow { Text("Объединится повторов папок"); Text("\(preview.duplicateFolders)") } }
   }
   Text("Существующие закладки сохранятся. Повторный импорт этого файла обновит совпавшие записи.").font(.caption).foregroundStyle(.secondary)
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   HStack {
    Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
    Button("Импортировать") {
     do { try model.commitBookmarkImport(preview); dismiss() } catch { self.error = error.localizedDescription }
    }.keyboardShortcut(.defaultAction)
   }
  }.padding(24).frame(width: 450)
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
