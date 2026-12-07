import SwiftUI

struct SiteZoomImportButton: View {
 let model: BrowserModel
 @State private var preview: SiteZoomPreview?
 @State private var preparing: Task<Void, Never>?
 @State private var importing = false
 @State private var notice: String?

 var body: some View {
  HStack {
   if preparing != nil {
    ProgressView().controlSize(.small)
    Text("Читаю настройки масштаба…").font(.caption)
    Button("Отмена", action: cancel)
   } else {
    Menu {
     Button("Из Яндекс Браузера…") { prepare(SessionImportStore.yandexPreferences) }
     Button("Из файла Preferences…", action: chooseFile)
    } label: { Label("Перенести масштаб сайтов…", systemImage: "plus.magnifyingglass") }
    .disabled(!model.canReadSiteZoom)
   }
  }
  .onChange(of: model.profile) { cancel(); preview = nil }
  .onDisappear(perform: cancel)
  .sheet(item: $preview) { reviewed in
   review(reviewed)
  }
  .alert("Перенос масштаба сайтов", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
   Button("OK") { notice = nil }
  } message: { Text(notice ?? "") }
 }

 private func review(_ reviewed: SiteZoomPreview) -> some View {
  VStack(alignment: .leading, spacing: 12) {
   Text("Перенос масштаба сайтов").font(.headline)
   Text("Для сайтов со своим масштабом в TAIGA сохранятся текущие значения. Общий масштаб профиля останется прежним.")
   List(reviewed.plan.rows) { row in
    HStack {
     Text(row.entry.host).lineLimit(1)
     Spacer()
     Text(row.entry.percent.formatted(.percent.scale(1))).monospacedDigit()
     switch row.decision {
     case .add: Text("Будет перенесён").foregroundStyle(.secondary)
     case .existing: Text("Уже настроен").foregroundStyle(.secondary)
     case .sameDefault: Text("Равен общему").foregroundStyle(.secondary)
     }
    }
   }.frame(height: min(270, CGFloat(reviewed.plan.rows.count) * 28 + 14))
   if reviewed.plan.skipped > 0 {
    Text("Пропущено записей: \(reviewed.plan.skipped).").font(.caption).foregroundStyle(.secondary)
   }
   HStack {
    if importing { ProgressView().controlSize(.small) }
    Spacer()
    Button("Закрыть", role: .cancel) { preview = nil }.keyboardShortcut(.cancelAction)
     .disabled(importing)
    Button("Перенести \(reviewed.plan.additions.count)") { apply(reviewed) }
     .keyboardShortcut(.defaultAction).disabled(importing || reviewed.plan.additions.isEmpty)
   }
  }
  .padding(20).frame(width: 490)
  .interactiveDismissDisabled(importing)
 }
 private func chooseFile() {
  let panel = NSOpenPanel()
  panel.message = "Выбери файл Preferences из профиля браузера."
  panel.canChooseDirectories = false
  panel.allowsMultipleSelection = false
  panel.begin { response in
   if response == .OK, let url = panel.url { prepare(url) }
  }
 }
 private func prepare(_ source: URL) {
  preparing = Task {
   defer { if !Task.isCancelled { preparing = nil } }
   do {
    let result = try await model.previewSiteZoomImport(source)
    if !Task.isCancelled { preview = result }
   } catch {
    if !Task.isCancelled { notice = error.localizedDescription }
   }
  }
 }
 private func cancel() {
  preparing?.cancel()
  preparing = nil
 }
 private func apply(_ reviewed: SiteZoomPreview) {
  importing = true
  Task {
   defer { importing = false; preview = nil }
   do {
    let count = try await model.commitSiteZoomImport(reviewed)
    model.status = "Масштаб перенесён для сайтов: \(count)"
   } catch { notice = error.localizedDescription }
  }
 }
}
