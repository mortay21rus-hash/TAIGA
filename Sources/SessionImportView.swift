import SwiftUI
import AppKit

struct SessionImportButton: View {
 @Bindable var model: BrowserModel
 @State private var preview: SessionImportPreview?
 @State private var reading: Task<Void, Never>?
 @State private var generation = UUID()
 @State private var busy = false
 @State private var error = ""

 private func cancel() { generation = UUID(); reading?.cancel(); reading = nil; busy = false }
 private func prepare(_ source: URL, kind: SessionImportKind = .open) {
  cancel(); error = ""; busy = true; let request = generation
  reading = Task {
   do {
    let prepared = try await model.previewSessionImport(source, kind: kind)
    guard generation == request else { return }; preview = prepared
   } catch is CancellationError { }
   catch { if generation == request { self.error = error.localizedDescription } }
   if generation == request { busy = false; reading = nil }
  }
 }
 private func chooseFile(kind: SessionImportKind) {
  guard let window = model.settingsWindow else { return }
  let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
  panel.title = "Перенос вкладок"
  panel.message = "Выбери файл \(kind.filePrefix) или папку Sessions исходного браузера."
  panel.beginSheetModal(for: window) { response in if response == .OK, let source = panel.url { prepare(source, kind: kind) } }
 }
 var body: some View {
  HStack {
   if busy {
    ProgressView().controlSize(.small)
    Text("Читаю сохранённые вкладки…").font(.caption)
    Spacer(); Button("Отмена") { cancel() }
   } else {
    Menu {
     Button("Открытые вкладки из Яндекса…") { prepare(SessionImportStore.yandexSessions) }
     Button("Недавно закрытые из Яндекса…") { prepare(SessionImportStore.yandexSessions, kind: .closed) }
     Divider()
     Button("Открытые вкладки из файла…") { chooseFile(kind: .open) }
     Button("Недавно закрытые из файла…") { chooseFile(kind: .closed) }
    } label: { Label("Перенести вкладки…", systemImage: "square.and.arrow.down") }
     .disabled(model.sessionStoreError != nil)
   }
  }
  .sheet(item: $preview) { SessionImportSheet(model: model, preview: $0) }
  .alert("Перенос вкладок", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("OK") { error = "" } } message: { Text(error) }
  .onChange(of: model.profile) { cancel(); preview = nil }
  .onDisappear { cancel(); preview = nil }
 }
}
private struct SessionImportSheet: View {
 @Bindable var model: BrowserModel
 let preview: SessionImportPreview
 @Environment(\.dismiss) private var dismiss
 @State private var error = ""
 @State private var dialogID = UUID()
 @State private var excludedIDs: Set<String> = []

 var body: some View {
  let available = Set(preview.newTabs.map(\.id))
  let selected = available.subtracting(excludedIDs)
  let closed = preview.kind == .closed
  let remainingSpace = max(0, ClosedTabHistory.capacity - preview.destinationTabIDs.count)
  VStack(alignment: .leading, spacing: 12) {
   Text(closed ? "Перенос недавно закрытых вкладок" : "Перенос открытых вкладок").font(.headline)
   Text("Профиль: \(BrowserModel.profiles.first { $0.0 == preview.profile }?.1 ?? preview.profile)")
   Text(preview.source.path).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
   Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
    GridRow { Text("Найдено вкладок"); Text("\(preview.session.tabs.count)"); Text("Закреплено"); Text("\(preview.session.tabs.filter(\.pinned).count)") }
    GridRow { Text("Добавится"); Text("\(selected.count)"); Text(preview.mergeOpenTabs ? "Уже учтено" : "Уже перенесено"); Text("\(preview.alreadyPresent)") }
    GridRow { Text("Окон в источнике"); Text("\(preview.session.windowCount)"); Text("Пропущено вкладок"); Text("\(preview.session.skippedTabs)") }
   }.font(.callout)
   List(preview.session.tabs) { tab in
    Toggle(isOn: Binding(
     get: { available.contains(tab.id) && !excludedIDs.contains(tab.id) },
     set: { include in
      if include { excludedIDs.remove(tab.id) } else { excludedIDs.insert(tab.id) }
     }
    )) {
     HStack(spacing: 10) {
      Image(systemName: tab.pinned ? "pin.fill" : "globe").foregroundStyle(.secondary).frame(width: 16).accessibilityLabel(tab.pinned ? "Закреплена" : "Вкладка")
      VStack(alignment: .leading, spacing: 3) {
       Text(tab.title.isEmpty ? tab.url : tab.title).lineLimit(1)
       Text(tab.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
     }
    }.toggleStyle(.checkbox).disabled(!available.contains(tab.id)).padding(.vertical, 2)
   }.frame(height: 180).clipShape(.rect(cornerRadius: 8))
   Text(closed ? "Текущие записи в истории и открытые вкладки сохранятся." : "Существующие вкладки и активная страница сохранятся.").font(.callout)
   if preview.mergeOpenTabs {
    Text("Уже открытые вкладки с тем же адресом и закреплением учитываются по одной.").font(.caption).foregroundStyle(.secondary)
   }
   Text(BrowserModel.sessionImportLimitations(navigationSupported: preview.navigationSupported, kind: preview.kind)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
   if closed && selected.count > remainingSpace {
    Text("В историю поместится до \(remainingSpace) новых записей. Выбери меньше вкладок.").font(.caption).foregroundStyle(.secondary)
   }
   if preview.session.skippedTabs > 0 { Text("Пропущено неподдерживаемых вкладок: \(preview.session.skippedTabs)").font(.caption).foregroundStyle(.secondary) }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
   HStack {
    Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
    Button("Перенести") {
     do { try model.commitSessionImport(preview, tabIDs: selected); dismiss() } catch { self.error = error.localizedDescription }
    }.keyboardShortcut(.defaultAction).disabled(selected.isEmpty || (closed && selected.count > remainingSpace))
   }
  }.padding(24).frame(width: 570)
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
