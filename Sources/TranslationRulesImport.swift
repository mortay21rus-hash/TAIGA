import Foundation

struct TranslationRulesPreview: Sendable {
 let id = UUID()
 let profile: String
 let revision: UUID
 let baseline: Set<String>
 let additions: Set<String>
 let alreadyPresent: Int
 let skipped: Int
}

private enum TranslationRulesImport {
 static func read(_ source: URL) throws -> (hosts: Set<String>, skipped: Int) {
  guard source.isFileURL else { throw BrowserFailure(message: "Нужен файл настроек Яндекс Браузера.") }
  let file = source.standardizedFileURL.resolvingSymlinksInPath()
  let data = try SessionImportStore.readFile(file, limit: 16 * 1024 * 1024, cancellable: true)
  guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let timed = (root["translate_site_blocklist_with_time"] ?? [:]) as? [String: Any],
        let legacy = (root["translate_site_blacklist"] ?? []) as? [Any] else {
   throw BrowserFailure(message: "Не удалось прочитать исключения автоперевода из файла настроек.")
  }
  var hosts: Set<String> = []
  var skipped = 0
  func insertHost(_ value: Any) {
   guard let name = value as? String else { skipped += 1; return }
   let host = (name.hasSuffix(".") ? String(name.dropLast()) : name).lowercased()
   guard !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."), SiteZoomEntry.validHost(host) else {
    skipped += 1; return
   }
   hosts.insert(host)
  }
  for (host, value) in timed {
   try Task.checkCancellation()
   guard let stamp = value as? String, (1...19).contains(stamp.utf8.count),
         stamp.utf8.allSatisfy({ (48...57).contains($0) }), Int64(stamp) != nil else { skipped += 1; continue }
   insertHost(host)
  }
  for host in legacy {
   try Task.checkCancellation()
   insertHost(host)
  }
  return (hosts, skipped)
 }
}

extension BrowserModel {
 func cancelTranslationRulesImport() {
  translationRulesImportRequest = UUID()
  pendingTranslationRulesImport = nil
 }

 func previewTranslationRules(_ source: URL = SessionImportStore.yandexPreferences) async throws -> TranslationRulesPreview {
  try ensureTranslationRulesImport()
  let owner = profile, revision = sessionImportRevision, baseline = pageTranslationExcludedSites
  let task = Task.detached(priority: .userInitiated) { try TranslationRulesImport.read(source) }
  let snapshot = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
  try Task.checkCancellation()
  try ensureTranslationRulesImport()
  guard owner == profile, revision == sessionImportRevision, baseline == pageTranslationExcludedSites else {
   throw translationRulesChanged()
  }
  let additions = snapshot.hosts.subtracting(baseline)
  return .init(profile: owner, revision: revision, baseline: baseline, additions: additions,
               alreadyPresent: snapshot.hosts.count - additions.count, skipped: snapshot.skipped)
 }

 func commitTranslationRulesImport(_ preview: TranslationRulesPreview) async throws -> Int {
  try ensureTranslationRulesImport()
  guard preview.profile == profile, preview.revision == sessionImportRevision,
        preview.baseline == pageTranslationExcludedSites else { throw translationRulesChanged() }
  cancelTranslationRulesImport()
  await applyPageTranslationRules(preview.baseline.union(preview.additions))
  return preview.additions.count
 }

 func translationRulesImportCommand(_ arguments: [String: Any], operation: String) async throws -> Any {
  try ensureTranslationRulesImport()
  switch operation {
  case "preview_translation_rules":
   var source = SessionImportStore.yandexPreferences
   if let path = arguments["path"] {
    guard let path = path as? String, path.hasPrefix("/") else {
     throw BrowserFailure(message: "Нужен абсолютный путь к файлу Preferences.")
    }
    source = URL(fileURLWithPath: path)
   }
   cancelTranslationRulesImport()
   let request = translationRulesImportRequest
   let preview = try await previewTranslationRules(source)
   guard request == translationRulesImportRequest else { throw CancellationError() }
   pendingTranslationRulesImport = preview
   return ["previewID": preview.id.uuidString, "profile": preview.profile, "additions": preview.additions.sorted(),
           "alreadyPresent": preview.alreadyPresent, "skipped": preview.skipped] as [String: Any]
  case "import_translation_rules":
   guard let preview = pendingTranslationRulesImport, arguments["previewID"] as? String == preview.id.uuidString else {
    throw BrowserFailure(message: "Сначала подготовь перенос исключений автоперевода.")
   }
   let added = try await commitTranslationRulesImport(preview)
   return ["profile": preview.profile, "added": added, "skipped": preview.skipped] as [String: Any]
  case "cancel_translation_rules":
   cancelTranslationRulesImport()
   return ["cancelled": true]
  default: throw BrowserFailure(message: "Неизвестная операция переноса исключений.")
  }
 }

 private func ensureTranslationRulesImport() throws {
  guard !AppConfiguration.isPrivate, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Перенос исключений доступен в обычном окне после загрузки профиля.")
  }
 }

 private func translationRulesChanged() -> BrowserFailure {
  .init(message: "Профиль или исключения автоперевода изменились. Подготовь перенос заново.")
 }
}
