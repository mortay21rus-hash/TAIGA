import SwiftUI
import AppKit

private enum DownloadListFilter: String, CaseIterable, Identifiable {
 case all, current, completed, stopped
 var id: Self { self }
 var title: String { switch self { case .all: "Все"; case .current: "Текущие"; case .completed: "Готовые"; case .stopped: "Прерванные" } }
 func matches(_ item: Download) -> Bool {
  let current = item.isActive || item.canResume || item.canCancel
  switch self { case .all: return true; case .current: return current; case .completed: return item.complete; case .stopped: return !item.complete && !current }
 }
}
struct DownloadsView: View {
 @Bindable var model: BrowserModel
 @State private var fileError: String?
 @State private var query = ""
 @State private var filter: DownloadListFilter = .all
 private var visible: [Download] {
  let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
  return model.downloads.filter { item in
   filter.matches(item) && (text.isEmpty || item.name.localizedStandardContains(text) || item.path.localizedStandardContains(text) || item.sourceHost?.localizedStandardContains(text) == true)
  }
 }
 private func fileURL(_ item: Download) -> URL? {
  guard item.complete, item.path.hasPrefix("/"), item.path != "/" else { return nil }
  guard FileManager.default.fileExists(atPath: item.path) else { fileError = "Файл не найден. Возможно, он был перемещён или удалён."; return nil }
  return URL(fileURLWithPath: item.path)
 }
 private func open(_ item: Download) {
  guard let url = fileURL(item) else { return }
  if !NSWorkspace.shared.open(url) { fileError = "macOS не удалось открыть этот файл." }
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 16) {
   HStack { Text("Загрузки").font(.title2); Spacer(); Text("\(visible.count) из \(model.downloads.count)").font(.caption).foregroundStyle(.secondary) }
   if let host = model.threatProtection.lastBlockedDownloadHost {
    HStack(spacing: 8) {
     Label("Загрузка с \(host) заблокирована", systemImage: "exclamationmark.shield")
      .font(.callout).lineLimit(2).help(host)
     Spacer(minLength: 0)
     Button("Закрыть предупреждение", systemImage: "xmark") { model.threatProtection.dismissDownloadWarning() }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
   }
   TextField("Найти файл, папку или сайт", text: $query).textFieldStyle(.roundedBorder)
   Picker("Состояние загрузки", selection: $filter) { ForEach(DownloadListFilter.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
   if model.downloads.isEmpty {
    ContentUnavailableView("Загрузок пока нет", systemImage: "arrow.down.circle")
   } else {
    List(visible) { item in
     HStack(spacing: 12) {
      Image(systemName: item.statusSymbol).foregroundStyle(.secondary).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
       Text(item.name).lineLimit(1)
       Text(item.statusText).font(.caption).foregroundStyle(.secondary)
       if let host = item.sourceHost, !host.isEmpty { Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
       if let time = item.sourceStartMicroseconds, time > 0 {
        let date = Date(timeIntervalSince1970: Double(time - 11_644_473_600_000_000) / 1_000_000)
        Text(date, format: .dateTime.day().month().year().hour().minute()).font(.caption).foregroundStyle(.secondary)
       }
       if item.isActive {
        if item.percent >= 0 { ProgressView(value: Double(item.percent), total: 100) }
        else { ProgressView().controlSize(.small) }
       }
      }
      Spacer()
      if item.complete, item.path.hasPrefix("/"), item.path != "/" {
       Button("Открыть") { open(item) }
       Button("Показать") {
        if let url = fileURL(item) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
       }
      } else {
       if item.canResume {
        Button { model.downloadAction(item.id, action: 1) } label: { Image(systemName: "play.fill") }.help("Продолжить").accessibilityLabel("Продолжить загрузку " + item.name)
       } else if item.isActive {
        Button { model.downloadAction(item.id, action: 0) } label: { Image(systemName: "pause.fill") }.help("Приостановить").accessibilityLabel("Приостановить загрузку " + item.name)
       }
       if item.canCancel {
        Button { model.downloadAction(item.id, action: 2) } label: { Image(systemName: "xmark") }.help("Отменить загрузку").accessibilityLabel("Отменить загрузку " + item.name)
       }
      }
     }.padding(.vertical, 6).accessibilityElement(children: .contain)
      .contextMenu {
       if item.complete, item.path.hasPrefix("/"), item.path != "/" { Button("Открыть") { open(item) }; Button("Показать в Finder") { if let url = fileURL(item) { NSWorkspace.shared.activateFileViewerSelecting([url]) } } }
       Button("Скопировать имя") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.name, forType: .string) }
       if item.path.hasPrefix("/"), item.path != "/" { Button("Скопировать путь") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.path, forType: .string) } }
       if item.canRemoveFromList {
        Divider()
        Button("Убрать из списка") {
         do { try model.removeDownloadFromList(item.id) }
         catch { fileError = error.localizedDescription }
        }
       }
      }
    }.listStyle(.inset).buttonStyle(.borderless)
     .overlay { if visible.isEmpty { ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass", description: Text("Попробуй другое имя файла или состояние загрузки.")) } }
   }
  }.padding(20).frame(minWidth: 480, idealWidth: 560, minHeight: 320, idealHeight: 420)
   .onChange(of: model.profile) { query = ""; filter = .all; fileError = nil }
   .alert("Загрузки", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) { Button("OK", role: .cancel) { fileError = nil } } message: { Text(fileError ?? "") }
 }
}

private extension Download {
 var statusSymbol: String {
  if complete { return "checkmark.circle" }
  if cancelled { return "xmark.circle" }
  if interrupted == true { return "exclamationmark.circle" }
  return "arrow.down.circle"
 }
 var statusText: String {
  if sourceState == .cancelled { return "Отменено" }
  if sourceState == .inProgress { return "Незавершено в исходном браузере" }
  if cancelled { return interrupted == nil ? "Прервано" : "Отменено" }
  if complete { return "Готово" }
  if shutdownPaused == true && canResume { return percent > 0 ? "Приостановлено · \(percent) %" : "Приостановлено" }
  if interrupted == true { return percent > 0 ? "Прервано · \(percent) %" : "Прервано" }
  if paused { return "Приостановлено" }
  return percent < 0 ? "Загружается…" : "\(percent) %"
 }
}

extension BrowserModel {
 @discardableResult func downloadAction(_ id: String, action: Int) -> Bool {
  guard let item = downloads.first(where: { $0.id == id }),
        item.engineSession == downloadSession else { return false }
  switch action {
  case 0: guard item.isActive, !item.paused else { return false }
  case 1: guard item.canResume else { return false }
  case 2: guard item.canCancel else { return false }
  default: return false
  }
  let accepted = TAEngineDownloadAction(profile, Int32(item.engineID), Int32(action))
  if !accepted { status = "Эта загрузка уже завершена или прервана" }
  return accepted
 }
}
