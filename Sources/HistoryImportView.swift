import SwiftUI
import AppKit

struct HistoryImportButton: View {
 @Bindable var model: BrowserModel
 @State private var preview: HistoryImportPreview?
 @State private var downloadPreview: DownloadImportPreview?
 @State private var reading: Task<Void, Never>?
 @State private var generation = UUID()
 @State private var busy = false
 @State private var error = ""
 private func cancel() { generation = UUID(); reading?.cancel(); reading = nil; busy = false }
 private func prepare(_ source: URL, downloads: Bool = false) {
  cancel(); error = ""; busy = true; let request = generation
  reading = Task {
   do {
    if downloads {
     let value = try await model.previewDownloadImport(source)
     if request == generation { downloadPreview = value }
    } else {
     let value = try await model.previewHistoryImport(source)
     if request == generation { preview = value }
    }
   }
   catch is CancellationError { }
   catch { if request == generation { self.error = error.localizedDescription } }
   if request == generation { busy = false; reading = nil }
  }
 }
 private func chooseFile(downloads: Bool = false) {
  guard let window = model.settingsWindow else { return }
  let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
  panel.title = downloads ? "Перенос списка загрузок" : "Перенос истории"
  panel.message = "Выбери файл History после обычного закрытия исходного браузера. Сначала откроется предварительный просмотр."
  panel.beginSheetModal(for: window) { response in if response == .OK, let source = panel.url { prepare(source, downloads: downloads) } }
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 8) {
   if busy { HStack { ProgressView().controlSize(.small); Text("Читаю историю…"); Spacer(); Button("Отмена") { cancel() } } }
   else {
    Menu {
     Button("Из Яндекс Браузера…") { prepare(SessionImportStore.yandexSessions.deletingLastPathComponent().appendingPathComponent("History")) }
     Button("Из файла History…") { chooseFile() }
    } label: { Label("Перенести историю посещений…", systemImage: "clock.arrow.circlepath") }
     .disabled(!model.engine.features.historyImport || model.historyImportBusy)
    Menu {
     Button("Из Яндекс Браузера…") { prepare(SessionImportStore.yandexSessions.deletingLastPathComponent().appendingPathComponent("History"), downloads: true) }
     Button("Из файла History…") { chooseFile(downloads: true) }
    } label: { Label("Перенести список загрузок…", systemImage: "arrow.down.circle") }
   }
   if let job = model.historyImportJob {
    Text("Профиль: \(BrowserModel.profiles.first { $0.0 == job.profile }?.1 ?? job.profile)").font(.caption).foregroundStyle(.secondary)
    switch job.status {
    case .running: HStack { ProgressView().controlSize(.small); Text("Перенос истории идёт в фоне. Смена профиля и выход дождутся завершения.").font(.caption) }
    case .succeeded: Label("История перенесена: адресов \(job.processedPages), новых посещений \(job.addedVisits).", systemImage: "checkmark.circle").font(.caption)
    case .failed, .uncertain: Label(job.message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
    }
   }
  }
  .sheet(item: $preview) { HistoryImportSheet(model: model, preview: $0) }
  .sheet(item: $downloadPreview) { DownloadImportSheet(model: model, preview: $0) }
  .alert("Перенос истории", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("OK") { error = "" } } message: { Text(error) }
  .onChange(of: model.profile) { cancel(); preview = nil; downloadPreview = nil }
  .onDisappear { cancel(); preview = nil; downloadPreview = nil }
 }
}
private struct DownloadImportSheet: View {
 @Bindable var model: BrowserModel
 let preview: DownloadImportPreview
 @Environment(\.dismiss) private var dismiss
 @State private var error = ""
 @State private var dialogID = UUID()
 var body: some View {
  let changes = model.downloadImportChanges(preview)
  VStack(alignment: .leading, spacing: 12) {
   Text("Перенос списка загрузок").font(.headline)
   Text("Профиль «\(model.profileTitle)» · Найдено \(preview.snapshot.entries.count) · Новых \(changes.added)")
   Text(preview.snapshot.source.path).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
   Text("При переносе сохраняются даты, статусы, пути к файлам и сайты загрузки.").font(.callout)
   if changes.sourceHostsAdded > 0 {
    Text("Сайты добавятся в \(changes.sourceHostsAdded) сохранённых записей.").font(.callout)
   }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   HStack {
    Spacer()
    Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
    Button(changes.isEmpty ? "Готово" : "Перенести") {
     do { try model.commitDownloadImport(preview); dismiss() }
     catch { self.error = error.localizedDescription }
    }.keyboardShortcut(.defaultAction)
   }
  }.padding(24).frame(width: 510)
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
private struct HistoryImportSheet: View {
 @Bindable var model: BrowserModel
 let preview: HistoryImportPreview
 @Environment(\.dismiss) private var dismiss
 @State private var error = ""
 @State private var dialogID = UUID()
 var body: some View {
  VStack(alignment: .leading, spacing: 12) {
   Text("Перенос истории посещений").font(.headline)
   Text("Профиль: \(BrowserModel.profiles.first { $0.0 == preview.profile }?.1 ?? preview.profile)")
   Text(preview.snapshot.source.path).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
   Text("Адресов: \(preview.snapshot.pages.count) · Отдельных посещений: \(preview.snapshot.visits.count)")
   List(Array(preview.snapshot.pages.prefix(20)), id: \.sourceID) { page in
    VStack(alignment: .leading, spacing: 3) { Text(page.title.isEmpty ? page.url : page.title).lineLimit(1); Text(page.url).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
   }.frame(height: 180).clipShape(.rect(cornerRadius: 8))
   if preview.snapshot.pages.count > 20 { Text("Для проверки показаны первые 20 адресов. Перенесётся весь прочитанный список.").font(.caption).foregroundStyle(.secondary) }
   Text("Даты и отдельные посещения сохранятся. Существующая история останется, совпавшие посещения не дублируются. Исходный файл не изменяется.").font(.callout)
   Text("После подтверждения перенос продолжится в фоне. Результат появится здесь, в разделе «Данные». Cookies, входы, пароли и история загрузок этим действием не переносятся.").font(.caption).foregroundStyle(.secondary)
   if preview.snapshot.skippedPages > 0 || preview.snapshot.skippedVisits > 0 { Text("Пропущено неподдерживаемых адресов: \(preview.snapshot.skippedPages), посещений: \(preview.snapshot.skippedVisits)").font(.caption).foregroundStyle(.secondary) }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   HStack { Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction); Button("Перенести") { do { try model.startHistoryImport(preview); dismiss() } catch { self.error = error.localizedDescription } }.keyboardShortcut(.defaultAction) }
  }.padding(24).frame(width: 570)
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
