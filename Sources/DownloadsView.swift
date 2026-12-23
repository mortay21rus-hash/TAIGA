import SwiftUI
import AppKit
import UniformTypeIdentifiers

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
  guard item.complete, item.hasPath else { return nil }
  guard FileManager.default.fileExists(atPath: item.path) else { fileError = "Файл не найден. Возможно, он был перемещён или удалён."; return nil }
  return URL(fileURLWithPath: item.path)
 }
 private func open(_ item: Download) {
  guard let url = fileURL(item) else { return }
  if !NSWorkspace.shared.open(url) { fileError = "macOS не удалось открыть этот файл." }
 }
 var body: some View {
  let results = visible
  VStack(alignment: .leading, spacing: 10) {
   HStack(spacing: 10) {
    PanelHeading(title: "Загрузки", symbol: "arrow.down.to.line", color: .blue, compact: true)
    Text("\(results.count) из \(model.downloads.count)").monospacedDigit().foregroundStyle(.secondary)
    Spacer(minLength: 0)
    LibraryCloseButton(model: model)
   }
   PanelSearchField(title: "Найти файл, папку или сайт", text: $query)
    .accessibilityIdentifier("downloads.search")
   if let host = model.threatProtection.lastBlockedDownloadHost {
    HStack(spacing: 8) {
     Label("Загрузка с \(host) заблокирована", systemImage: "exclamationmark.shield")
      .font(.callout).lineLimit(2).help(host)
     Spacer(minLength: 0)
     Button("Закрыть предупреждение", systemImage: "xmark") { model.threatProtection.dismissDownloadWarning() }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
    }.padding(12).background(.orange.opacity(0.15), in: .rect(cornerRadius: 16))
   }
   HStack(spacing: 4) {
    ForEach(DownloadListFilter.allCases) { group in
     Button { filter = group } label: {
      Text(BrowserUI.string(group.title)).font(.system(size: 12, weight: .medium))
       .lineLimit(1).minimumScaleFactor(0.85)
       .frame(maxWidth: .infinity, minHeight: 27)
       .foregroundStyle(filter == group ? Color.white : Color.primary)
       .background(filter == group ? Color.accentColor : Color.clear, in: .capsule)
       .contentShape(.capsule)
     }
     .buttonStyle(.plain)
     .accessibilityAddTraits(filter == group ? .isSelected : [])
     .accessibilityIdentifier("downloads.filter." + group.rawValue)
    }
   }.padding(4).panelSurface()
    .accessibilityElement(children: .contain).accessibilityLabel("Состояние загрузки")
   Group {
    if model.downloads.isEmpty {
     empty("Загрузок пока нет", "Скачанные файлы появятся здесь.", "arrow.down.circle")
    } else if results.isEmpty {
     empty("Ничего не найдено", "Попробуй другое имя или состояние загрузки.", "magnifyingglass")
    } else {
     List(results) { item in
      row(item)
       .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
       .listRowBackground(Color.clear)
     }
     .listStyle(.plain).scrollContentBackground(.hidden).padding(.vertical, 4)
    }
   }
   .frame(maxWidth: .infinity, maxHeight: .infinity)
   .panelSurface()
  }
  .onChange(of: model.profile) { query = ""; filter = .all; fileError = nil }
  .alert("Загрузки", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
   Button("OK", role: .cancel) { fileError = nil }
  } message: { Text(BrowserUI.string(fileError ?? "")) }
 }

 private func empty(_ title: String, _ detail: String, _ symbol: String) -> some View {
  VStack(spacing: 9) {
   Image(systemName: symbol).font(.system(size: 32, weight: .medium)).foregroundStyle(.secondary)
   Text(BrowserUI.string(title)).font(.title3.bold())
   Text(BrowserUI.string(detail)).foregroundStyle(.primary.opacity(0.7))
   if !model.downloads.isEmpty {
    Button("Показать все загрузки") { filter = .all; query = "" }
     .buttonStyle(.glass).padding(.top, 4)
   }
  }.padding(15)
 }

 private func fileLabel(_ item: Download) -> some View {
  let icon = item.fileIcon
  return HStack(spacing: 10) {
   Image(systemName: icon.symbol).font(.system(size: 16, weight: .medium))
    .foregroundStyle(icon.color).frame(width: 32, height: 36)
    .background(icon.color.opacity(0.12), in: .rect(cornerRadius: 10))
    .accessibilityHidden(true)
   VStack(alignment: .leading, spacing: 3) {
    Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
    HStack(spacing: 4) {
     Image(systemName: item.statusSymbol).foregroundStyle(item.statusColor).accessibilityHidden(true)
     Text(BrowserUI.string(item.statusText)).monospacedDigit().fixedSize()
     if let size = item.sizeLabel { Text("·  " + size).lineLimit(1).minimumScaleFactor(0.84) }
    }.font(.caption).foregroundStyle(.primary.opacity(0.78))
    if item.isActive {
     if item.percent >= 0 {
      ProgressView(value: Double(min(item.percent, 100)), total: 100).controlSize(.small)
     } else { ProgressView().progressViewStyle(.linear).controlSize(.small) }
    } else {
     HStack(spacing: 6) {
      if let date = item.startDate {
       Text(date, format: .dateTime.day().month(.abbreviated).hour().minute().locale(BrowserUI.locale)).fixedSize()
      }
      if let host = item.sourceHost, !host.isEmpty {
       Text(host).lineLimit(1).truncationMode(.middle)
      }
     }.font(.caption2).foregroundStyle(.secondary)
    }
   }.frame(maxWidth: .infinity, alignment: .leading)
  }.contentShape(.rect).help(item.name)
 }

 private func row(_ item: Download) -> some View {
  HStack(spacing: 7) {
   if item.complete && item.hasPath {
    Button { open(item) } label: { fileLabel(item) }
     .buttonStyle(.plain).accessibilityLabel(BrowserUI.string("Открыть") + " " + item.name)
    actionButton("Показать в Finder", symbol: "folder", item: item) { reveal(item) }
   } else {
    fileLabel(item)
    if item.canResume {
     actionButton("Продолжить загрузку", symbol: "play.fill", item: item) { model.downloadAction(item.id, action: 1) }
    } else if item.isActive {
     actionButton("Приостановить загрузку", symbol: "pause.fill", item: item) { model.downloadAction(item.id, action: 0) }
    }
    if item.canCancel {
     actionButton("Отменить загрузку", symbol: "xmark", item: item) { model.downloadAction(item.id, action: 2) }
    }
   }
   SpringMenu { closeMenu in actions(item, closeMenu: closeMenu) } label: {
    Image(systemName: "ellipsis").frame(width: 22, height: 26).contentShape(.rect)
   }.fixedSize()
    .accessibilityIdentifier("downloads.actions").help("Действия с файлом").accessibilityLabel(BrowserUI.string("Действия с файлом ") + item.name)
  }
  .frame(minHeight: 60)
  .contentShape(.rect).accessibilityElement(children: .contain)
  .contextMenu { actions(item) }
 }

 private func actionButton(_ title: String, symbol: String, item: Download, action: @escaping () -> Void) -> some View {
  Button(action: action) {
   Image(systemName: symbol).frame(width: 25, height: 28).contentShape(.rect)
  }.buttonStyle(.plain).help(BrowserUI.string(title)).accessibilityLabel(BrowserUI.string(title) + " " + item.name)
 }

 private func reveal(_ item: Download) {
  if let url = fileURL(item) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
 }

 @ViewBuilder private func actions(_ item: Download, closeMenu: @escaping () -> Void = {}) -> some View {
  if item.complete && item.hasPath {
   Button("Открыть") { closeMenu(); open(item) }
   Button("Показать в Finder") { closeMenu(); reveal(item) }
   Divider()
  }
  Button("Скопировать имя") { closeMenu(); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.name, forType: .string) }
  if item.hasPath {
   Button("Скопировать путь") { closeMenu(); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.path, forType: .string) }
  }
  if item.canRemoveFromList {
   Divider()
   Button("Убрать из списка") {
    closeMenu()
    do { try model.removeDownloadFromList(item.id) }
    catch { fileError = error.localizedDescription }
   }
  }
 }
}

private extension Download {
 var hasPath: Bool { path.hasPrefix("/") && path != "/" }

 var startDate: Date? {
  // Both sources use Chromium's epoch. Imported times are in microseconds,
  // while the native callback supplies milliseconds as a decimal string.
  let seconds: Double
  if let time = sourceStartMicroseconds, time > 0 { seconds = Double(time) / 1_000_000 }
  else if let raw = nativeStart, let time = Int64(raw), time > 0 { seconds = Double(time) / 1_000 }
  else { return nil }
  return Date(timeIntervalSince1970: seconds - 11_644_473_600)
 }

 var sizeLabel: String? {
  func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file).locale(BrowserUI.locale)) }
  if !complete, let receivedBytes, receivedBytes > 0, let totalBytes, totalBytes > receivedBytes {
   return size(receivedBytes) + BrowserUI.string(" из ") + size(totalBytes)
  }
  if let bytes = [receivedBytes, totalBytes].compactMap({ $0 }).first(where: { $0 > 0 }) { return size(bytes) }
  return nil
 }

 var fileIcon: (symbol: String, color: Color) {
  let ext = (name as NSString).pathExtension.lowercased()
  if ext == "pdf" { return ("doc.richtext.fill", .red) }
  if ["dmg", "pkg"].contains(ext) { return ("shippingbox.fill", .orange) }
  guard let type = UTType(filenameExtension: ext) else { return ("doc.fill", .blue) }
  if type.conforms(to: .image) { return ("photo.fill", .indigo) }
  if type.conforms(to: .movie) { return ("film.fill", .purple) }
  if type.conforms(to: .audio) { return ("music.note", .pink) }
  if type.conforms(to: .archive) { return ("doc.zipper", .orange) }
  if type.conforms(to: .spreadsheet) { return ("tablecells.fill", .green) }
  return ("doc.fill", .blue)
 }

 var statusColor: Color {
  if complete { return .green }
  if cancelled { return .secondary }
  return interrupted == true || paused ? .orange : .blue
 }
 var statusSymbol: String {
  if complete { return "checkmark.circle" }
  if cancelled { return "xmark.circle" }
  if paused || shutdownPaused == true { return "pause.circle" }
  if interrupted == true { return "exclamationmark.circle" }
  return "arrow.down.circle"
 }
 var statusText: String {
  if sourceState == .cancelled { return "Отменено" }
  if sourceState == .inProgress { return "Не завершено" }
  if cancelled { return interrupted == nil ? "Прервано" : "Отменено" }
  if complete { return "Готово" }
  if shutdownPaused == true && canResume { return percent > 0 ? "\(BrowserUI.string("Приостановлено")) · \(percent) %" : "Приостановлено" }
  if interrupted == true { return percent > 0 ? "\(BrowserUI.string("Прервано")) · \(percent) %" : "Прервано" }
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
