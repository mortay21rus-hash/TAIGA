import Foundation

extension BrowserModel {
 nonisolated static func sessionImportLimitations(navigationSupported: Bool, kind: SessionImportKind = .open) -> String {
  let navigation = navigationSupported ? " Для кнопок «Назад» и «Вперёд» сохраняется до шести обычных веб-адресов в каждую сторону." : ""
  if kind == .closed {
   return "Перенесённые страницы будут доступны в разделе «Недавно закрытые» в истории. Вкладки из закрытых окон можно восстановить по одной.\(navigation)"
  }
  return "Переносятся текущие адреса, названия, порядок и закрепления вкладок. Обычные окна объединяются в текущем профиле.\(navigation) Формы, группы, cookies, входы и пароли этим действием не переносятся. Новые страницы загрузятся при выборе вкладки."
 }
 private struct NativeNavigation: Decodable {
  let selected: Int
  let entries: [NavigationTrail.Entry?]
 }
 func checkpointNavigation() {
  guard engine.features.portableNavigation else { return }
  for tab in tabs where tab.live && !tab.loading && tab.navigationCheckpointPending && (!tab.transient || tab.pinned) {
   guard let raw = TAEngineCopyNavigation(tab.id) else { continue }
   defer { free(raw) }
   let data = Data(String(cString: raw).utf8)
   guard let snapshot = try? JSONDecoder().decode(NativeNavigation.self, from: data),
         snapshot.entries.indices.contains(snapshot.selected) else { continue }
   if let current = snapshot.entries[snapshot.selected], current.url != tab.url { continue }
   let entries = snapshot.entries.map { entry in entry.flatMap { NavigationTrail.Entry(url: $0.url, title: $0.title) } }
   tab.navigationTrail = NavigationTrail(entries: entries, selected: snapshot.selected)
   tab.navigationCheckpointPending = false
  }
 }
 func sessionMigrationCommand(_ arguments: [String: Any]) async throws -> Any {
  let operation = arguments["operation"] as? String ?? "status"
  if ["history_status", "preview_history", "import_history", "cancel_history"].contains(operation) { return try await historyMigrationCommand(arguments) }
  if ["preview_downloads", "import_downloads", "cancel_downloads"].contains(operation) { return try await downloadMigrationCommand(arguments) }
  if ["preview_translation_rules", "import_translation_rules", "cancel_translation_rules"].contains(operation) {
   return try await translationRulesImportCommand(arguments, operation: operation)
  }
  switch operation {
  case "status":
   return ["profile": profile, "pending": pendingSessionImport.map { $0.controlSummary } ?? [:],
           "limitations": Self.sessionImportLimitations(navigationSupported: engine.features.portableNavigation),
           "sessionStoreError": sessionStoreError ?? "", "history": historyImportControlStatus] as [String: Any]
  case "preview_tabs", "preview_closed_tabs":
   let kind: SessionImportKind = operation == "preview_closed_tabs" ? .closed : .open
   let source: URL
   if let path = arguments["path"] {
    guard let path = path as? String, path.hasPrefix("/") else { throw BrowserFailure(message: "Нужен абсолютный путь к файлу вкладок или папке Sessions") }
    source = URL(fileURLWithPath: path)
   } else { source = SessionImportStore.yandexSessions }
   let request = UUID(); sessionImportRequest = request; pendingSessionImport = nil
   let preview = try await previewSessionImport(source, kind: kind)
   guard sessionImportRequest == request else { throw CancellationError() }
   pendingSessionImport = preview; return preview.controlSummary
  case "cancel_import":
   sessionImportRequest = UUID(); pendingSessionImport = nil; return ["cancelled": true]
  case "import_tabs", "import_closed_tabs":
   let kind: SessionImportKind = operation == "import_closed_tabs" ? .closed : .open
   guard let id = arguments["previewID"] as? String, let preview = pendingSessionImport, preview.id.uuidString == id,
         preview.kind == kind else { throw BrowserFailure(message: "Сначала создай предварительный просмотр переноса вкладок") }
   let tabIDs: Set<String>?
   if let selection = arguments["tabIDs"] {
    guard let ids = selection as? [String], !ids.isEmpty, Set(ids).count == ids.count else {
     throw BrowserFailure(message: "Нужен список уникальных вкладок из предпросмотра")
    }
    tabIDs = Set(ids)
   } else { tabIDs = nil }
   let added = try commitSessionImport(preview, tabIDs: tabIDs)
   return ["added": added, "profile": profile]
  case "recover_tab_history":
   guard let id = arguments["previewID"] as? String, let preview = pendingSessionImport, preview.id.uuidString == id, preview.kind == .open,
         let ids = arguments["tabIDs"] as? [String], !ids.isEmpty, Set(ids).count == ids.count else {
    throw BrowserFailure(message: "Выбери вкладки из текущего предпросмотра")
   }
   let restored = try recoverImportedNavigation(preview, ids: Set(ids))
   return ["restored": restored, "profile": profile]
  default: throw BrowserFailure(message: "Неизвестная операция переноса")
  }
 }
 private func ensureSessionImport() throws {
  guard !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись завершения смены профиля или закрытия окна") }
 }
 private func sessionImportDestination(_ kind: SessionImportKind) -> [String] {
  kind == .closed ? recentlyClosed.map(\.id) : tabs.map(\.id)
 }
 func previewSessionImport(_ source: URL, kind: SessionImportKind = .open) async throws -> SessionImportPreview {
  try ensureSessionImport()
  if kind == .closed, AppConfiguration.isPrivate {
   throw BrowserFailure(message: "Перенос закрытых вкладок доступен в обычном окне")
  }
  let owner = profile, baseline = sessionImportDestination(kind), revision = sessionImportRevision
  let worker = Task.detached(priority: .userInitiated) { try SessionImportStore.readImport(source, kind: kind) }
  let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  try Task.checkCancellation(); try ensureSessionImport()
  guard owner == profile, revision == sessionImportRevision, baseline == sessionImportDestination(kind) else { throw BrowserFailure(message: "Профиль или список вкладок изменился. Подготовь перенос ещё раз.") }
  let supported = engine.features.portableNavigation
  let recoverable = supported && kind == .open ? Set(recoverableNavigation(snapshot.session).keys) : []
  return .init(source: snapshot.source, profile: owner, kind: kind, revision: revision, destinationTabIDs: baseline,
               session: snapshot.session, favicons: snapshot.favicons, navigationSupported: supported, recoverableTabIDs: recoverable,
               mergeOpenTabs: kind == .open && snapshot.fromDirectory,
               newTabs: sessionImportCandidates(snapshot.session, kind: kind, mergeOpenTabs: snapshot.fromDirectory))
 }
 private func validateSessionPreview(_ preview: SessionImportPreview) throws {
  try ensureSessionImport()
  guard preview.profile == profile, preview.revision == sessionImportRevision,
        preview.destinationTabIDs == sessionImportDestination(preview.kind),
        preview.newTabs == sessionImportCandidates(preview.session, kind: preview.kind, mergeOpenTabs: preview.mergeOpenTabs) else {
   throw BrowserFailure(message: "Профиль или список вкладок изменился. Подготовь перенос ещё раз.")
  }
 }
 private func sessionImportCandidates(_ session: ImportedBrowserSession, kind: SessionImportKind, mergeOpenTabs: Bool) -> [ImportedSessionTab] {
  if kind == .closed {
   let previous = importedClosedTabIDs.union(recentlyClosed.map(\.id))
   return session.tabs.filter { !previous.contains($0.id) }
  }
  struct Page: Hashable { let url: String; let pinned: Bool }
  let existingIDs = Set(tabs.map(\.id))
  let candidates = session.tabs.filter { !existingIDs.contains($0.id) }
  guard mergeOpenTabs else { return candidates }
  // A tab already matched by identity accounts for only that source row.
  let sourceIDs = Set(session.tabs.map(\.id))
  var openPages: [Page: Int] = [:]
  for tab in tabs where !tab.transient && !sourceIDs.contains(tab.id) {
   let url = BrowserAddress.canonicalTabURL(tab.restorationURL ?? tab.url)
   openPages[.init(url: url, pinned: tab.pinned), default: 0] += 1
  }
  return candidates.filter { tab in
   let page = Page(url: BrowserAddress.canonicalTabURL(tab.url), pinned: tab.pinned)
   guard let count = openPages[page], count > 0 else { return true }
   openPages[page] = count - 1
   return false
  }
 }
 private func recoverableNavigation(_ session: ImportedBrowserSession) -> [String: NavigationTrail] {
  let source = Dictionary(uniqueKeysWithValues: session.tabs.map { ($0.id, $0) })
  var recoverable: [String: NavigationTrail] = [:]
  for tab in tabs where !tab.live && !tab.transient && !tab.hasRestoredNavigation && tab.restorationURL == nil && tab.navigationTrail == nil {
   guard let entry = source[tab.id], entry.url == tab.url, let trail = entry.navigationTrail else { continue }
   recoverable[tab.id] = trail
  }
  return recoverable
 }
 private func recoverImportedNavigation(_ preview: SessionImportPreview, ids: Set<String>) throws -> Int {
  try validateSessionPreview(preview)
  let trails = recoverableNavigation(preview.session).filter { ids.contains($0.key) }
  guard engine.features.portableNavigation, ids.isSubset(of: preview.recoverableTabIDs), trails.count == ids.count else {
   throw BrowserFailure(message: "Вкладки уже открыты или изменились. Подготовь перенос ещё раз.")
  }
  var session = persistedSession
  for index in session.tabs.indices {
   if let trail = trails[session.tabs[index].id] { session.tabs[index].navigationTrail = trail }
  }
  try SessionImportStore(directory: directory).saveSession(session, profile: profile)
  for tab in tabs {
   if let trail = trails[tab.id] { tab.navigationTrail = trail }
  }
  pendingSessionImport = nil
  return trails.count
 }
 @discardableResult func commitSessionImport(_ preview: SessionImportPreview, tabIDs: Set<String>? = nil) throws -> Int {
  try validateSessionPreview(preview)
  let candidates = preview.newTabs
  let chosen = tabIDs.map { ids in candidates.filter { ids.contains($0.id) } } ?? candidates
  if let tabIDs, tabIDs.isEmpty || chosen.count != tabIDs.count {
   throw BrowserFailure(message: "В предпросмотре нет одной из выбранных вкладок для переноса")
  }
  var added = chosen.map {
   SavedTab(id: $0.id, url: $0.url, title: $0.title, pinned: $0.pinned, favicon: preview.favicons[$0.url], navigationTrail: $0.navigationTrail)
  }
  guard !added.isEmpty else { if pendingSessionImport?.id == preview.id { pendingSessionImport = nil }; return 0 }
  if preview.kind == .closed {
   let merged = added + recentlyClosed
   guard merged.count <= ClosedTabHistory.capacity else {
    throw BrowserFailure(message: "В историю поместится до \(max(0, ClosedTabHistory.capacity - recentlyClosed.count)) новых записей. Выбери меньше вкладок.")
   }
   let history = ClosedTabHistory(tabs: merged, importedIDs: importedClosedTabIDs.union(added.map(\.id)))
   try SessionImportStore(directory: directory).saveClosedHistory(history, profile: profile)
   recentlyClosed = history.tabs; importedClosedTabIDs = history.importedIDs
   pendingSessionImport = nil; status = "Перенесено \(added.count) закрытых вкладок"
   return added.count
  }
  let original = persistedSession, store = SessionImportStore(directory: directory)
  var session = original; session.tabs += added
  do { try store.saveSession(session, profile: profile) }
  catch SessionStorageFailure.tooLarge where added.contains(where: { $0.favicon != nil }) {
   for index in added.indices { added[index].favicon = nil }
   session.tabs = original.tabs + added
   try store.saveSession(session, profile: profile)
  }
  // The disk transaction succeeded. Appending idle BrowserTab models does not
  // create Chromium views, navigate to source websites, or alter the selection.
  tabs.append(contentsOf: added.map(BrowserTab.init))
  pendingSessionImport = nil; sessionStoreError = nil; status = "Перенесено вкладок: \(added.count)"
  coordinator?.layout(); scheduleSave(); return added.count
 }
}

extension SessionImportPreview {
 var controlSummary: [String: Any] {
  let available = Set(newTabs.map(\.id))
  var result: [String: Any] = ["previewID": id.uuidString, "source": source.path, "profile": profile,
   "kind": kind.rawValue, "tabs": session.tabs.count,
   "pinned": session.tabs.filter(\.pinned).count, "windows": session.windowCount, "added": addedTabs,
   "alreadyPresent": alreadyPresent, "skipped": session.skippedTabs,
   "ignoredCommands": session.ignoredCommands.map { ["command": $0.key, "count": $0.value] },
   "items": session.tabs.map { ["id": $0.id, "url": $0.url, "title": $0.title, "pinned": $0.pinned, "available": available.contains($0.id),
                                 "recoverableHistory": recoverableTabIDs.contains($0.id),
                                 "historyEntries": navigationSupported ? ($0.navigationTrail.map { $0.entries.count - 1 } ?? 0) : 0] as [String: Any] },
   "limitations": BrowserModel.sessionImportLimitations(navigationSupported: navigationSupported, kind: kind)]
  if kind == .closed { result["remainingSpace"] = max(0, ClosedTabHistory.capacity - destinationTabIDs.count) }
  return result
 }
}
