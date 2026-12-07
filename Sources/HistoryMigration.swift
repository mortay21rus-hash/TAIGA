import Foundation

struct HistoryImportPreview: Identifiable, Sendable {
 let id = UUID()
 let profile: String
 let revision: UUID
 let snapshot: ImportedHistorySnapshot
 var controlSummary: [String: Any] {
  ["previewID": id.uuidString, "profile": profile, "source": snapshot.source.path,
   "pages": snapshot.pages.count, "visits": snapshot.visits.count,
   "skippedPages": snapshot.skippedPages, "skippedVisits": snapshot.skippedVisits]
 }
 func wireParameters() throws -> String {
  guard snapshot.pages.allSatisfy({ $0.visitCount <= Int32.max && $0.typedCount <= Int32.max }) else { throw HistoryImportFailure.invalid }
  let parameters: [String: Any] = [
   "pages": snapshot.pages.map { ["id": String($0.sourceID), "url": $0.url, "title": $0.title,
    "visitCount": $0.visitCount, "typedCount": $0.typedCount, "lastVisit": String($0.lastVisitMicroseconds), "hidden": $0.hidden] as [String: Any] },
   "visits": snapshot.visits.map { ["id": String($0.sourceID), "pageId": String($0.pageID), "time": String($0.timeMicroseconds),
    "fromVisit": String($0.fromVisit), "transition": String($0.transition), "duration": String($0.durationMicroseconds)] }
  ]
  let data = try JSONSerialization.data(withJSONObject: parameters)
  guard data.count <= 64 * 1024 * 1024 else { throw BrowserFailure(message: "История больше 64 МБ в формате одного атомарного переноса") }
  return String(decoding: data, as: UTF8.self)
 }
}
struct HistoryImportJob: Codable, Sendable, Identifiable {
 enum Status: String, Codable, Sendable { case running, succeeded, failed, uncertain }
 let id: String
 let profile: String
 var status: Status
 var processedPages = 0
 var addedVisits = 0
 var message = ""
}
struct DownloadImportPreview: Identifiable, Sendable {
 let id = UUID()
 let profile: String
 let revision: UUID
 let snapshot: ImportedDownloadSnapshot
}

struct DownloadImportChanges {
 let added: Int
 let sourceHostsAdded: Int
 var isEmpty: Bool { added == 0 && sourceHostsAdded == 0 }
}

extension BrowserModel {
 func previewHistoryImport(_ source: URL) async throws -> HistoryImportPreview {
  guard !isTransitioning, !closing, !historyImportBusy else { throw BrowserFailure(message: "Дождись завершения текущей операции") }
  let owner = profile, revision = sessionImportRevision
  let worker = Task.detached(priority: .userInitiated) { try HistoryImport.read(source) }
  let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  try Task.checkCancellation()
  guard owner == profile, revision == sessionImportRevision, !isTransitioning, !closing, !historyImportBusy else { throw BrowserFailure(message: "Профиль изменился. Подготовь перенос истории ещё раз.") }
  return .init(profile: owner, revision: revision, snapshot: snapshot)
 }
 @discardableResult func startHistoryImport(_ preview: HistoryImportPreview) throws -> HistoryImportJob {
  guard !isTransitioning, !closing, !historyImportBusy, !extensionPackageBusy, preview.profile == profile, preview.revision == sessionImportRevision else { throw BrowserFailure(message: "Профиль изменился или другая операция ещё идёт. Подготовь перенос ещё раз.") }
  guard engine.features.historyImport, engine.features.browserProtocolControl, engineControlLive, extensionsReady, !extensionsLoading else { throw BrowserFailure(message: "Нужен готовый движок TAIGA с поддержкой переноса истории") }
  let job = HistoryImportJob(id: UUID().uuidString, profile: profile, status: .running)
  let target = engineControlID, revision = sessionImportRevision
  historyImportBusy = true; historyImportJob = job; pendingHistoryImport = nil
  Task {
   defer {
    historyImportBusy = false
    if let operation = deferredCloseOperation { deferredCloseOperation = nil; requestTransition(operation) }
   }
   var dispatched = false
   do {
    let parameters = try await Task.detached(priority: .userInitiated) { try preview.wireParameters() }.value
    guard profile == job.profile, revision == sessionImportRevision, !closing else { throw BrowserFailure(message: "Профиль изменился до отправки истории") }
    dispatched = true
    let result = try await devtools(target, "Extensions.importHistory", encodedParameters: parameters)
    guard profile == job.profile, revision == sessionImportRevision,
          let pages = result["pages"] as? Int, pages == preview.snapshot.pages.count,
          let visits = result["visits"] as? Int, visits >= 0, visits <= preview.snapshot.visits.count else { throw BrowserFailure(message: "Не удалось получить полный отчёт о переносе") }
    var completed = job; completed.status = .succeeded; completed.processedPages = pages; completed.addedVisits = visits
    historyImportJob = completed; status = "История перенесена: адресов \(pages), новых посещений \(visits)"
   } catch {
    // A missing reply cannot prove whether an atomic backend commit happened.
    // A later reviewed reimport safely deduplicates already committed visits.
    var uncertain = job; uncertain.status = dispatched ? .uncertain : .failed
    uncertain.message = dispatched ? "Результат переноса не подтверждён: \(error.localizedDescription). Проверь историю и подготовь перенос ещё раз; повторный перенос не дублирует прежние посещения." : "Перенос не запущен: \(error.localizedDescription)"
    historyImportJob = uncertain; status = uncertain.message
   }
  }
  return job
 }
 var historyImportControlStatus: [String: Any] {
  ["available": engine.features.historyImport, "running": historyImportBusy,
   "job": historyImportJob.flatMap { try? JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? [:],
   "pending": pendingHistoryImport?.controlSummary ?? [:]]
 }
 func historyMigrationCommand(_ arguments: [String: Any]) async throws -> Any {
  switch arguments["operation"] as? String {
  case "history_status":
   if let id = arguments["jobID"] as? String, id != historyImportJob?.id { throw BrowserFailure(message: "Операция переноса истории не найдена") }
   return historyImportControlStatus
  case "cancel_history": historyImportRequest = UUID(); pendingHistoryImport = nil; return ["cancelledPreview": true, "running": historyImportBusy]
  case "preview_history":
   let source: URL
   if let value = arguments["path"] {
    guard let path = value as? String, path.hasPrefix("/") else { throw BrowserFailure(message: "Нужен абсолютный путь к файлу History") }
    source = URL(fileURLWithPath: path)
   } else { source = SessionImportStore.yandexSessions.deletingLastPathComponent().appendingPathComponent("History") }
   let request = UUID(); historyImportRequest = request; pendingHistoryImport = nil
   let preview = try await previewHistoryImport(source)
   guard request == historyImportRequest else { throw CancellationError() }
   pendingHistoryImport = preview; return preview.controlSummary
  case "import_history":
   guard let id = arguments["previewID"] as? String, let preview = pendingHistoryImport, preview.id.uuidString == id else { throw BrowserFailure(message: "Сначала создай предварительный просмотр истории") }
   let job = try startHistoryImport(preview)
   return try JSONSerialization.jsonObject(with: JSONEncoder().encode(job))
  default: throw BrowserFailure(message: "Неизвестная операция переноса истории")
  }
 }
}

extension BrowserModel {
 func previewDownloadImport(_ source: URL) async throws -> DownloadImportPreview {
  guard !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись завершения смены профиля") }
  let owner = profile, revision = sessionImportRevision
  let worker = Task.detached(priority: .userInitiated) { try HistoryImport.readDownloads(source) }
  let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  try Task.checkCancellation()
  guard owner == profile, revision == sessionImportRevision, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Профиль изменился. Подготовь перенос загрузок ещё раз.")
  }
  return .init(profile: owner, revision: revision, snapshot: snapshot)
 }
 private func planDownloadImport(_ preview: DownloadImportPreview) -> (entries: [ImportedDownload], hosts: [String: String]) {
  let existing = Dictionary(storedDownloads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  var entries: [ImportedDownload] = [], hosts: [String: String] = [:]
  for entry in preview.snapshot.entries {
   guard let download = existing[entry.recordID] else { entries.append(entry); continue }
   if download.removedFromList == true { continue }
   if download.sourceHost?.isEmpty != false, download.engineID == 0, download.engineSession.isEmpty,
      download.sourceStartMicroseconds == entry.startMicroseconds, download.sourceState == entry.state,
      download.path == entry.path, let host = entry.sourceHost {
    hosts[entry.recordID] = host
   }
  }
  return (entries, hosts)
 }
 func downloadImportChanges(_ preview: DownloadImportPreview) -> DownloadImportChanges {
  let plan = planDownloadImport(preview)
  return .init(added: plan.entries.count, sourceHostsAdded: plan.hosts.count)
 }
 @discardableResult func commitDownloadImport(_ preview: DownloadImportPreview) throws -> DownloadImportChanges {
  guard preview.profile == profile, preview.revision == sessionImportRevision, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Профиль изменился. Подготовь перенос загрузок ещё раз.")
  }
  let plan = planDownloadImport(preview)
  let changes = DownloadImportChanges(added: plan.entries.count, sourceHostsAdded: plan.hosts.count)
  guard !changes.isEmpty else { return changes }
  let target = try checkedDownloadHistoryFile()
  let rows = plan.entries.map { entry in
   let complete = entry.state == .complete
   let name = entry.path.isEmpty ? "Файл" : URL(fileURLWithPath: entry.path).lastPathComponent
   return Download(id: entry.recordID, engineID: 0, engineSession: "", name: name,
                   path: entry.path, percent: complete ? 100 : -1, complete: complete,
                   cancelled: !complete, paused: false,
                   sourceState: entry.state, sourceStartMicroseconds: entry.startMicroseconds, sourceHost: entry.sourceHost)
  }
  var merged = storedDownloads
  var hosts = plan.hosts
  for index in merged.indices {
   if let host = hosts.removeValue(forKey: merged[index].id) { merged[index].sourceHost = host }
  }
  merged += rows
  try writePrivateProfileData(JSONEncoder().encode(merged), to: target)
  downloadsByProfile[profile] = merged
  status = "Перенос списка загрузок завершён"
  return changes
 }
 func removeDownloadFromList(_ id: String) throws {
  guard !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись завершения смены профиля.") }
  var rows = storedDownloads
  guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].canRemoveFromList else {
   throw BrowserFailure(message: "Из списка можно убрать завершённую или отменённую загрузку.")
  }
  let item = rows[index]
  // Retain only the identity needed to suppress a native replay or repeated import.
  rows[index] = Download(id: item.id, engineID: item.engineID, engineSession: item.engineSession,
                         name: "", path: "", percent: -1, complete: item.complete, cancelled: item.cancelled,
                         paused: false, nativeStart: item.nativeStart, removedFromList: true)
  if !AppConfiguration.isPrivate {
   try writePrivateProfileData(JSONEncoder().encode(rows), to: checkedDownloadHistoryFile())
  }
  downloadsByProfile[profile] = rows
 }
 private func checkedDownloadHistoryFile() throws -> URL {
  let target = directory.appendingPathComponent("downloads-\(profile).json")
  guard FileManager.default.fileExists(atPath: target.path) else { return target }
  let saved: [Download]
  do { saved = try JSONDecoder().decode([Download].self, from: Data(contentsOf: target)) }
  catch { throw BrowserFailure(message: "История загрузок TAIGA не читается. Исходная копия сохранена.") }
  guard Set(saved.map(\.id)).isSubset(of: Set(storedDownloads.map(\.id))) else {
   throw BrowserFailure(message: "Список загрузок на диске изменился. Перезапусти TAIGA и повтори действие.")
  }
  return target
 }
 func downloadMigrationCommand(_ arguments: [String: Any]) async throws -> Any {
  switch arguments["operation"] as? String {
  case "preview_downloads":
   let source: URL
   if let value = arguments["path"] {
    guard let path = value as? String, path.hasPrefix("/") else { throw BrowserFailure(message: "Нужен абсолютный путь к файлу History") }
    source = URL(fileURLWithPath: path)
   } else { source = SessionImportStore.yandexSessions.deletingLastPathComponent().appendingPathComponent("History") }
   let request = UUID(); downloadImportRequest = request; pendingDownloadImport = nil
   let preview = try await previewDownloadImport(source)
   guard request == downloadImportRequest else { throw CancellationError() }
   pendingDownloadImport = preview
   let changes = downloadImportChanges(preview)
   return ["previewID": preview.id.uuidString, "profile": preview.profile, "source": preview.snapshot.source.path,
           "downloads": preview.snapshot.entries.count, "added": changes.added,
           "sourceHostsAdded": changes.sourceHostsAdded] as [String: Any]
  case "cancel_downloads":
   downloadImportRequest = UUID(); pendingDownloadImport = nil
   return ["cancelled": true]
  case "import_downloads":
   guard let id = arguments["previewID"] as? String, let preview = pendingDownloadImport, preview.id.uuidString == id else {
    throw BrowserFailure(message: "Сначала создай предварительный просмотр загрузок")
   }
   let changes = try commitDownloadImport(preview)
   pendingDownloadImport = nil
   return ["profile": profile, "added": changes.added, "sourceHostsAdded": changes.sourceHostsAdded] as [String: Any]
  default: throw BrowserFailure(message: "Неизвестная операция переноса загрузок")
  }
 }
}

private extension ImportedDownload {
 var recordID: String { "download-history-" + guid.uuidString.lowercased() }
}
