import Foundation
import CoreFoundation

struct SiteZoomPreview: Identifiable, Sendable {
 let id = UUID()
 let profile: String
 let revision: UUID
 let plan: SiteZoomPlan
}

extension BrowserModel {
 var canReadSiteZoom: Bool {
  engine.features.siteZoomImport && engineControlLive && extensionsReady && !extensionsLoading && !isTransitioning && !closing
 }
 func cancelSiteZoomImport() {
  pendingSiteZoomImport = nil
  siteZoomImportRequest = UUID()
 }
 func previewSiteZoomImport(_ source: URL) async throws -> SiteZoomPreview {
  let owner = profile, revision = sessionImportRevision
  guard canReadSiteZoom else { throw BrowserFailure(message: "Масштаб сайтов пока недоступен в этом профиле.") }
  let worker = Task.detached(priority: .userInitiated) {
   let file = source.standardizedFileURL.resolvingSymlinksInPath()
   let data: Data
   do { data = try SessionImportStore.readFile(file, limit: SiteZoomImport.maximumBytes, cancellable: true) }
   catch SessionImportFailure.tooLarge { throw SiteZoomImportFailure.tooLarge }
   catch SessionImportFailure.invalid { throw SiteZoomImportFailure.invalid }
   return try SiteZoomImport.parse(data)
  }
  let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  try Task.checkCancellation()
  guard owner == profile, revision == sessionImportRevision else { throw siteZoomProfileChanged() }
  let result = try await readSiteZoom()
  try Task.checkCancellation()
  return .init(profile: owner, revision: revision, plan: .init(snapshot: snapshot, current: result.state))
 }
 func commitSiteZoomImport(_ preview: SiteZoomPreview) async throws -> Int {
  guard preview.profile == profile, preview.revision == sessionImportRevision else { throw siteZoomProfileChanged() }
  let additions = preview.plan.additions
  guard !additions.isEmpty else { return 0 }
  let result = try await readSiteZoom([
   "defaultLevel": preview.plan.defaultLevel,
   "entries": additions.map { ["host": $0.host, "level": $0.level] as [String: Any] }
  ])
  guard result.added == additions.count else { throw BrowserFailure(message: "Не удалось подтвердить перенос всех масштабов.") }
  return result.added
 }
 private func readSiteZoom(_ parameters: [String: Any] = [:]) async throws -> (state: SiteZoomState, added: Int) {
  guard canReadSiteZoom else { throw BrowserFailure(message: "Масштаб сайтов пока недоступен в этом профиле.") }
  let revision = sessionImportRevision, generation = engineControlGeneration
  let result = try await devtools(engineControlID, "TAIGA.siteZoom", parameters)
  guard revision == sessionImportRevision, generation == engineControlGeneration else { throw siteZoomProfileChanged() }
  switch result["status"] as? String {
  case "ok":
   let data = try JSONSerialization.data(withJSONObject: result)
   let state = try JSONDecoder().decode(SiteZoomState.self, from: data)
   guard let added = result["added"] as? Int, added >= 0,
         SiteZoomEntry.validLevel(state.defaultLevel),
         state.entries.allSatisfy({ SiteZoomEntry.validHost($0.host) && SiteZoomEntry.validLevel($0.level) }) else {
    throw BrowserFailure(message: "Не удалось прочитать текущий масштаб сайтов.")
   }
   return (.init(defaultLevel: state.defaultLevel, entries: state.entries.sorted { $0.host < $1.host }), added)
  case "stale": throw BrowserFailure(message: "Масштаб изменился после предпросмотра. Подготовь перенос заново.")
  case "tooMany": throw BrowserFailure(message: "В профиле слишком много настроек масштаба для переноса.")
  default: throw BrowserFailure(message: "Не удалось обработать настройки масштаба сайтов.")
  }
 }
 private func siteZoomProfileChanged() -> BrowserFailure {
  .init(message: "Профиль изменился. Подготовь перенос масштаба заново.")
 }
 func currentSiteZoom() async throws -> SiteZoomState { try await readSiteZoom().state }

 func setDefaultSiteZoom(_ percent: Int) async throws -> SiteZoomState {
  guard let factor = SiteZoomState.presets[percent] else { throw BrowserFailure(message: "Выбери масштаб из списка.") }
  let current = try await currentSiteZoom()
  let expectedLevel = log(factor) / log(1.2)
  if SiteZoomEntry.equal(current.defaultLevel, expectedLevel) { return current }
  let result = try await evaluateCoreSettings(.appearance, expression: """
   new Promise(resolve => chrome.settingsPrivate.setDefaultZoom(\(factor), resolve))
   """)
  guard result as? Bool == true else { throw BrowserFailure(message: "Не удалось сохранить масштаб страниц.") }
  let updated = try await currentSiteZoom()
  guard SiteZoomEntry.equal(updated.defaultLevel, expectedLevel) else {
   throw BrowserFailure(message: "Не удалось подтвердить новый масштаб страниц.")
  }
  return updated
 }

 func resetSiteZoom(_ host: String) async throws -> SiteZoomState {
  guard SiteZoomEntry.validHost(host) else { throw BrowserFailure(message: "Нужен адрес сайта из списка масштабов.") }
  let before = try await currentSiteZoom()
  guard before.entries.contains(where: { $0.host == host }) else { return before }
  let json = String(decoding: try JSONEncoder().encode(host), as: UTF8.self)
  _ = try await evaluateCoreSettings(.savedZoom, expression: "chrome.send('removeZoomLevel', [\(json)]); true")
  let updated = try await currentSiteZoom()
  guard !updated.entries.contains(where: { $0.host == host }) else {
   throw BrowserFailure(message: "Не удалось сбросить масштаб сайта.")
  }
  return updated
 }

 private func siteZoomFields(_ state: SiteZoomState) -> [String: Any] {
  ["profile": profile, "defaultLevel": state.defaultLevel, "defaultPercent": state.defaultPercent,
   "entries": state.entries.map { ["host": $0.host, "level": $0.level, "percent": $0.percent] }]
 }

 func siteZoomSettingsCommand(_ arguments: [String: Any]) async throws -> Any {
  guard Set(arguments.keys).isSubset(of: ["action", "requiredBundle", "operation", "percent", "host"]),
        arguments["operation"] == nil || arguments["operation"] is String else {
   throw BrowserFailure(message: "Неверные параметры масштаба страниц.")
  }
  switch arguments["operation"] as? String ?? "list" {
  case "list" where arguments["percent"] == nil && arguments["host"] == nil:
   return siteZoomFields(try await currentSiteZoom())
  case "set_default" where arguments["host"] == nil:
   guard let number = arguments["percent"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
         let percent = Int(exactly: number.doubleValue) else { throw BrowserFailure(message: "Нужен масштаб в целых процентах.") }
   return siteZoomFields(try await setDefaultSiteZoom(percent))
  case "reset_site" where arguments["percent"] == nil:
   guard let host = arguments["host"] as? String else { throw BrowserFailure(message: "Нужен адрес сайта из списка масштабов.") }
   return siteZoomFields(try await resetSiteZoom(host))
  default: throw BrowserFailure(message: "Неизвестное действие с масштабом страниц.")
  }
 }

 func siteZoomCommand(_ arguments: [String: Any]) async throws -> Any {
  func entryFields(_ entry: SiteZoomEntry) -> [String: Any] {
   ["host": entry.host, "level": entry.level, "percent": entry.percent]
  }
  switch arguments["operation"] as? String ?? "list" {
  case "list", "set_default", "reset_site":
   return try await siteZoomSettingsCommand(arguments)
  case "preview":
   let source: URL
   if let path = arguments["path"] {
    guard let path = path as? String, path.hasPrefix("/") else {
     throw BrowserFailure(message: "Нужен абсолютный путь к файлу настроек Preferences.")
    }
    source = URL(fileURLWithPath: path)
   } else { source = SessionImportStore.yandexPreferences }
   cancelSiteZoomImport()
   let request = siteZoomImportRequest
   let preview = try await previewSiteZoomImport(source)
   guard request == siteZoomImportRequest else { throw CancellationError() }
   pendingSiteZoomImport = preview
   let plan = preview.plan
   return ["profile": preview.profile, "previewID": preview.id.uuidString, "skipped": plan.skipped,
           "additions": plan.additions.count, "existing": plan.existingCount, "sameDefault": plan.defaultCount,
           "entries": plan.rows.map { row in
            var fields = entryFields(row.entry)
            fields["decision"] = row.decision.rawValue
            return fields
           }] as [String: Any]
  case "import":
   guard let preview = pendingSiteZoomImport, arguments["previewID"] as? String == preview.id.uuidString else {
    throw BrowserFailure(message: "Сначала открой предпросмотр переноса масштаба.")
   }
   pendingSiteZoomImport = nil
   let added = try await commitSiteZoomImport(preview)
   return ["profile": preview.profile, "added": added] as [String: Any]
  case "cancel":
   cancelSiteZoomImport()
   return ["cancelled": true]
  default: throw BrowserFailure(message: "Неизвестное действие с масштабом сайтов.")
  }
 }
}
