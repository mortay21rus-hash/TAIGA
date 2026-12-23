import Foundation
import AppKit
import Network
import CoreFoundation

@MainActor final class ControlServer {
 weak var model: BrowserModel?
 var listener: NWListener?
 let token = UUID().uuidString + UUID().uuidString
 init(model: BrowserModel) {
  self.model = model
  do {
   let parameters = NWParameters.tcp; parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
   let listener = try NWListener(using: parameters); self.listener = listener
   listener.stateUpdateHandler = { [weak self, weak listener] state in
    guard case .ready = state, let port = listener?.port else { return }
    Task { @MainActor in
     guard let self, let model = self.model else { return }
     model.write(["port": String(port.rawValue), "token": self.token,
                  "bundle": Bundle.main.bundleIdentifier ?? ""], "control.json")
    }
   }
   listener.newConnectionHandler = { [weak self] connection in
    Task { @MainActor in guard let self else { return }; let client = ControlConnection(connection: connection, token: self.token) { [weak self] request in
     guard let model = self?.model else { throw BrowserFailure(message: "TAIGA закрыта") }; return try await model.command(request)
    }; client.start() }
   }
   listener.start(queue: .main)
  } catch { model.status = "MCP не запустился: \(error.localizedDescription)" }
 }
 func stop() { listener?.cancel(); if let model { try? FileManager.default.removeItem(at: model.directory.appendingPathComponent("control.json")) } }
}
@MainActor final class ControlConnection {
 let connection: NWConnection; let token: String
 let command: ([String: Any]) async throws -> Any
 var buffer = Data(); var responded = false
 init(connection: NWConnection, token: String, command: @escaping ([String: Any]) async throws -> Any) { self.connection = connection; self.token = token; self.command = command }
 func start() { connection.start(queue: .main); receive(); DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak self] in guard let self, !responded else { return }; connection.cancel() } }
 func receive() {
  connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, complete, error in
   MainActor.assumeIsolated {
    if let data { buffer.append(data) }
    guard buffer.count <= 2_000_000 else { reply(["error": "Request too large"], code: 413); return }
    if let separator = buffer.range(of: Data("\r\n\r\n".utf8)) {
     let header = String(decoding: buffer[..<separator.lowerBound], as: UTF8.self)
     let lines = header.components(separatedBy: "\r\n")
     guard lines.first == "POST /command HTTP/1.1" else { reply(["error": "Not found"], code: 404); return }
     var headers: [String: String] = [:]
     for line in lines.dropFirst() { let pair = line.split(separator: ":", maxSplits: 1); if pair.count == 2 { headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in: .whitespaces) } }
     guard headers["authorization"] == "Bearer \(token)", headers["origin"] == nil else { reply(["error": "Unauthorized"], code: 401); return }
     guard let length = Int(headers["content-length"] ?? ""), length >= 0, length <= 1_500_000 else { reply(["error": "Invalid length"], code: 400); return }
     let body = buffer[separator.upperBound...]
     if body.count >= length {
      do { guard let request = try JSONSerialization.jsonObject(with: Data(body.prefix(length))) as? [String: Any] else { throw BrowserFailure(message: "Invalid JSON") }
       Task { do { let result = try await command(request); reply(["result": result]) } catch { reply(["error": error.localizedDescription], code: 200) } }
      } catch { reply(["error": "Invalid JSON"], code: 400) }; return
     }
    }
    if complete || error != nil { connection.cancel() } else { receive() }
   }
  }
 }
 func reply(_ value: [String: Any], code: Int = 200) {
  guard !responded else { return }; responded = true
  buffer.removeAll(keepingCapacity: false)
  let data = (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])) ?? Data("{}".utf8)
  let header = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
  connection.send(content: Data(header.utf8) + data, completion: .contentProcessed { [connection] _ in connection.cancel() })
 }
}
extension BrowserModel {
 var controlTabRows: [[String: Any]] {
  var positions: [String: Int] = [:]
  for (index, tab) in ordered.enumerated() { positions[tab.id] = index }
  return tabs.enumerated().map { storedIndex, tab in
   ["id": tab.id, "url": tab.url, "title": tab.title, "pinned": tab.pinned, "index": positions[tab.id] ?? storedIndex,
    "active": tab.id == selected, "profile": profile, "loading": tab.loading, "live": tab.live,
    "popup": tab.openerID != nil, "standalone": tab.standalone, "frozen": tab.frozen, "discarded": tab.retainedDiscarded,
    "groupID": tab.groupID ?? "", "visibleInGroup": tab.pinned || tab.groupID == activeGroup,
    "blockedHost": tab.blockedHost ?? ""] as [String: Any]
  }
 }
 func command(_ p: [String: Any]) async throws -> Any {
  if let expected = p["requiredBundle"] {
   guard let identifier = expected as? String, identifier == Bundle.main.bundleIdentifier else {
    throw BrowserFailure(message: "Подключение MCP предназначено для другого экземпляра TAIGA")
   }
  }
  let action = p["action"] as? String ?? ""
  if isTransitioning && ["open", "activate", "navigate", "profile", "import_extensions", "authorize_update"].contains(action) { throw BrowserFailure(message: "Дождись закрытия или отмены перехода") }
  agentActive = true; coordinator?.window.contentView?.wantsLayer = true
  coordinator?.window.contentView?.layer?.borderWidth = 2; coordinator?.window.contentView?.layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.65).cgColor
  defer { agentActive = false; coordinator?.window.contentView?.layer?.borderWidth = 0 }
  let id = p["tab"] as? String ?? selected
  func notePageUse() {
   if let page = pageForControl(id), page.live, !page.retainedDiscarded { page.lastUsed = Date() }
  }
  switch action {
  case "text_edit":
   guard let coordinator else { throw BrowserFailure(message: "Окно браузера недоступно") }
   return try await coordinator.textEditor.command(p)
  case "private_windows":
   guard let coordinator else { throw BrowserFailure(message: "Окно браузера недоступно") }
   return try await coordinator.privateWindows.command(p)
  case "tabs":
   guard p["operation"] == nil || p["operation"] is String else { throw BrowserFailure(message: "Нужна строковая операция вкладок") }
   let operation = p["operation"] as? String ?? "list"
   if operation == "list" { return controlTabRows }
   guard ["pin", "move"].contains(operation) else { throw BrowserFailure(message: "Неизвестная операция вкладок") }
   guard let targetID = p["tab"] as? String, !targetID.isEmpty else { throw BrowserFailure(message: "Укажи точный ID вкладки") }
   let changed: Bool
   if operation == "pin" {
    guard let value = p["pinned"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw BrowserFailure(message: "Закрепление должно быть true или false") }
    changed = try setTabPinned(targetID, pinned: value.boolValue)
   } else {
    guard let value = p["index"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
          let index = Int(exactly: value.doubleValue) else { throw BrowserFailure(message: "Нужна целая позиция вкладки") }
    let previous = ordered.firstIndex(where: { $0.id == targetID })
    changed = try moveTab(targetID, to: index) != previous
   }
   guard let target = tabs.first(where: { $0.id == targetID }), let index = ordered.firstIndex(where: { $0.id == targetID }) else { throw BrowserFailure(message: "Вкладка больше недоступна") }
   return ["operation": operation, "tab": targetID, "pinned": target.pinned, "index": index, "changed": changed, "tabs": controlTabRows] as [String: Any]
  case "diagnostics": return navigationEvents
  case "reopen": reopenClosedTab(); return ["id": selected]
  case "open":
   guard p["background"] == nil || p["background"] is Bool else { throw BrowserFailure(message: "Параметр background должен быть true или false") }
   let url = p["url"] as? String ?? "taiga://newtab"
   let background = p["background"] as? Bool == true
   if background && url != "taiga://newtab" && !extensionsReady {
    throw BrowserFailure(message: "Дождись готовности профиля перед открытием фоновой вкладки")
   }
   return ["id": newTab(url, select: !background).id]
  case "activate":
   let waking = tabs.first(where: { $0.id == id })?.retainedDiscarded == true
   select(id)
   if !waking, let t = current, t.live { _ = try? await devtools(t.id, "Page.setWebLifecycleState", ["state": "active"]) }
   return ["id": selected]
  case "close": close(id); return ["requested": true, "closed": !tabs.contains(where: { $0.id == id })]
  case "navigate": guard let t = tabs.first(where: { $0.id == id }), let url = p["url"] as? String else { throw BrowserFailure(message: "Нужны tab и url") }; navigate(url, tab: t); return true
  case "migration": return try await sessionMigrationCommand(p)
  case "start_tiles": return try await startTileCommand(p)
  case "site_zoom": return try await siteZoomCommand(p)
  case "bookmarks":
   let operation = p["operation"] as? String ?? "list"
   if operation == "show" { coordinator?.showBookmarks(); return ["shown": true] }
   if operation == "library" { return try JSONSerialization.jsonObject(with: JSONEncoder().encode(bookmarkLibrary)) }
   if operation == "folders" { return try JSONSerialization.jsonObject(with: JSONEncoder().encode(bookmarkFolders)) }
   if operation == "open_folder" {
    guard let folder = p["folderID"] as? String,
     Set(p.keys).isSubset(of: ["action", "operation", "requiredBundle", "folderID", "grouped", "includeChildren"]) else { throw BrowserFailure(message: "Нужен folderID папки закладок") }
    for key in ["grouped", "includeChildren"] where p[key] != nil {
     guard let value = p[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw BrowserFailure(message: "\(key): нужно true или false") }
    }
    return try openBookmarkFolder(folder, grouped: p["grouped"] as? Bool ?? false, includingChildren: p["includeChildren"] as? Bool ?? true)
   }
   if operation == "export" {
    try ensureBookmarkEditing()
    guard let format = BookmarkExportFormat(rawValue: p["format"] as? String ?? "html") else { throw BrowserFailure(message: "Формат экспорта: html или taiga") }
    let library = bookmarkLibrary, owner = profile, title = "Закладки TAIGA - \(profileTitle)"
    let data = try await Task.detached(priority: .userInitiated) { try BookmarkInterchange.export(library, format: format, title: title) }.value
    guard profile == owner, bookmarkLibrary == library, !isTransitioning, !closing else { throw BrowserFailure(message: "Закладки или профиль изменились во время экспорта") }
    return ["data": data.base64EncodedString(), "mimeType": format == .html ? "text/html" : "application/json",
            "filename": title + (format == .html ? ".html" : ".json"), "bookmarks": library.bookmarks.count, "folders": library.folders.count] as [String: Any]
   }
   func optionalID(_ key: String) throws -> String? {
    guard let value = p[key] else { return nil }
    guard let text = value as? String else { throw BrowserFailure(message: "Нужен строковый \(key)") }
    return text.isEmpty ? nil : text
   }
   if operation == "create_folder" || operation == "update_folder" {
    let previous: BookmarkFolder?
    if operation == "update_folder" {
     guard let id = p["id"] as? String, let found = bookmarkFolders.first(where: { $0.id == id }) else { throw BrowserFailure(message: "Папка не найдена") }
     previous = found
    } else { previous = nil }
    let parent = p["parentID"] == nil ? previous?.parentID : try optionalID("parentID")
    let folder = try setBookmarkFolder(id: previous?.id, title: p["title"] as? String ?? previous?.title ?? "", parentID: parent)
    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(folder))
   }
   if operation == "move" {
    guard let id = p["id"] as? String else { throw BrowserFailure(message: "Нужен ID закладки") }
    try moveBookmark(id, folderID: optionalID("folderID"))
    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(bookmarks.first { $0.id == id }!))
   }
   if operation == "preview_import" {
    guard let path = p["path"] as? String, path.hasPrefix("/") else { throw BrowserFailure(message: "Нужен абсолютный путь к файлу закладок") }
    let preview = try await previewBookmarkImport(URL(fileURLWithPath: path)); pendingBookmarkImport = preview
    return ["previewID": preview.id.uuidString, "source": preview.source.path, "profile": preview.profile,
            "bookmarks": preview.imported.bookmarks.count, "folders": preview.imported.folders.count,
            "added": preview.addedBookmarks, "updated": preview.updatedBookmarks,
            "addedFolders": preview.addedFolders, "updatedFolders": preview.updatedFolders,
            "duplicateBookmarks": preview.duplicateBookmarks, "duplicateFolders": preview.duplicateFolders,
            "favicons": preview.favicons.count] as [String: Any]
   }
   if operation == "import_favicons" {
    guard Set(p.keys).isSubset(of: ["action", "operation", "requiredBundle", "path", "profile"]),
          let owner = p["profile"] as? String, let path = p["path"] as? String, path.hasPrefix("/") else {
     throw BrowserFailure(message: "Укажи профиль и абсолютный путь к файлу Favicons")
    }
    return try await importBookmarkFavicons(URL(fileURLWithPath: path), into: owner)
   }
   if operation == "cancel_import" { pendingBookmarkImport = nil; return ["cancelled": true] }
   if operation == "import" {
    guard let id = p["previewID"] as? String, let preview = pendingBookmarkImport, preview.id.uuidString == id else { throw BrowserFailure(message: "Сначала создай предварительный просмотр импорта") }
    try commitBookmarkImport(preview); pendingBookmarkImport = nil
    return ["imported": preview.imported.bookmarks.count, "folders": preview.imported.folders.count, "profile": profile] as [String: Any]
   }
   if operation == "add" || operation == "update" {
    guard let url = p["url"] as? String, operation != "update" || p["id"] is String else { throw BrowserFailure(message: "Нужны адрес и ID изменяемой закладки") }
    let item = try setBookmark(id: operation == "update" ? p["id"] as? String : nil, title: p["title"] as? String ?? "", url: url)
    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
   }
   if operation == "remove" { guard let id = p["id"] as? String, removeBookmark(id) != nil else { throw BrowserFailure(message: "Закладка не найдена") } }
   guard operation == "list" || operation == "remove" else { throw BrowserFailure(message: "Неизвестная операция закладок") }
   return try JSONSerialization.jsonObject(with: JSONEncoder().encode(bookmarks))
  case "profiles": return Self.profiles.map { ["id": $0.0, "name": $0.1, "active": $0.0 == profile] as [String: Any] }
  case "memory":
   let diagnose = Bundle.main.bundleIdentifier == "app.taiga.browser.dev" && p["diagnostics"] as? Bool == true
   let operation = p["operation"] as? String
   if operation == "pressure_fixture" {
    let signals: [String: DispatchSource.MemoryPressureEvent] = ["normal": .normal, "warning": .warning, "critical": .critical]
    guard diagnose, let name = p["level"] as? String, let event = signals[name] else {
     throw BrowserFailure(message: "Симуляция нагрузки доступна в диагностике TAIGA Development.")
    }
    handleMemoryPressure(event)
   }
   let results = operation == "trim" ? await trimMemory(tab: p["tab"] as? String, trigger: .manual, diagnostics: diagnose) : []
   var reply: [String: Any] = ["inspecting": isTrimmingMemory, "live": tabs.filter { $0.live && !$0.retainedDiscarded }.count,
                               "sleeping": tabs.filter { $0.retainedDiscarded || (!$0.live && !$0.isNewTab) }.count,
                               "pressureMonitoring": memoryPressureSource != nil, "results": results]
   if diagnose { reply["pressurePending"] = memoryPressureScheduled || memoryPressureQueue.pending != nil }
   return reply
  case "downloads":
   if let operation = p["operation"], operation as? String != "list" {
    guard let action = operation as? String, let id = p["id"] as? String, !id.isEmpty else {
     throw BrowserFailure(message: "Укажи действие и ID загрузки.")
    }
    if action == "remove" {
     try removeDownloadFromList(id)
     return ["removed": true, "id": id] as [String: Any]
    }
    guard let code = ["pause": 0, "resume": 1, "cancel": 2][action], downloadAction(id, action: code) else { throw BrowserFailure(message: "Загрузка недоступна") }
    return ["requested": action, "id": id]
   }
   let data = try JSONEncoder().encode(downloads)
   return try JSONSerialization.jsonObject(with: data)
  case "profile": guard let name = p["profile"] as? String, Self.profiles.contains(where: { $0.0 == name }) else { throw BrowserFailure(message: "Неизвестный профиль") }; switchProfile(name); return ["profile": profile, "pending": isTransitioning] as [String: Any]
  case "evaluate":
   try await preparePageForControl(id)
   defer { if id == selected { coordinator?.pageBackdrop.refresh() } }
   return try await evaluate(p["expression"] as? String ?? "document.title", tab: id, userGesture: true)
  case "snapshot":
   try await preparePageForControl(id)
   return try await devtools(id, "Accessibility.getFullAXTree")
  case "translate":
   guard let tab = tabs.first(where: { $0.id == id }) else { throw BrowserFailure(message: "Вкладка не найдена") }
   let operation = p["operation"] as? String ?? "status"
   guard ["status", "translate", "original", "allow_site", "exclude_site"].contains(operation) else {
    throw BrowserFailure(message: "Неизвестное действие перевода")
   }
   if let value = p["source"] {
    guard operation == "translate", let tag = value as? String else {
     throw BrowserFailure(message: "Исходный язык можно выбрать при запуске перевода")
    }
    let source = PageTranslationLanguages.translationSource(tag)
    guard source != nil || tag == "auto" else { throw BrowserFailure(message: "Укажи исходный язык или auto") }
    if selected != id { select(id) }
    try await preparePageForControl(id)
    await translateWithSource(source, tab: tab)
   } else if operation == "original" { await showOriginal(tab: tab) }
   else if operation == "translate" { if selected != id { select(id) }; await prepareTranslation(tab: tab) }
   else if operation == "allow_site" || operation == "exclude_site" {
    guard let site = tab.pageTranslationHost, tab.blockedHost == nil else {
     throw BrowserFailure(message: "Для исключения нужна открытая страница сайта")
    }
    await setPageTranslationExcluded(operation == "exclude_site", for: site)
   }
   var state: [String: Any] = ["translated": tab.translated, "translating": translationIntent?.instance.id == id,
                               "provider": "TAIGA on-device translation", "message": tab.translationMessage,
                               "source": tab.translationSourceOverride ?? "auto",
                               "waitingForSystemTranslation": tab.translationSystemState == .waitingForRetry,
                               "missingLanguages": tab.translationMissingLanguages.sorted()]
   if let site = tab.pageTranslationHost {
    state["site"] = site
    state["siteAutoTranslate"] = !pageTranslationExcludedSites.contains(site)
    state["autoTranslateEnabled"] = canAutoTranslatePage(tab)
   }
   if let progress = tab.translationPackProgress {
    state["download"] = ["source": progress.source, "target": progress.target, "percent": progress.percent,
                         "receivedBytes": progress.receivedBytes, "totalBytes": progress.totalBytes, "retrying": progress.retrying]
   }
   return state
  case "video_translation":
   let operation = p["operation"] as? String ?? "status"
   let mediaID = p["mediaID"] as? String
   let useTab = p["tab"] != nil || mediaID == nil
   let tab = useTab ? tabs.first(where: { $0.id == id }) : nil
   guard ["status", "translate", "start", "original", "menu"].contains(operation),
         p["mediaID"] == nil || mediaID != nil, !useTab || tab != nil else {
    throw BrowserFailure(message: "Неизвестная вкладка, проигрыватель или действие перевода")
   }
   return try await videoTranslation(operation, tab: tab, mediaID: mediaID)
  case "events":
   guard let tab = tabs.first(where: { $0.id == id }) ?? miniAppPages.values.first(where: { $0.id == id }), tab.live else { throw BrowserFailure(message: "Вкладка не запущена") }
   if p["start"] as? Bool == true {
    eventSubscriptions.insert(tab.instance)
    for domain in ["Runtime", "Log", "Network"] { _ = try await devtools(id, domain + ".enable") }
   }
   if p["stop"] as? Bool == true {
    eventSubscriptions.remove(tab.instance)
    // Runtime also delivers the isolated text toolbar binding and frame lifecycle.
    for domain in ["Log", "Network"] { _ = try? await devtools(id, domain + ".disable") }
   }
   let entries = protocolEvents[id] ?? []
   if p["clear"] as? Bool == true { protocolEvents.removeValue(forKey: id) }
   return entries
  case "cdp":
   guard let method = p["method"] as? String else { throw BrowserFailure(message: "Нужен метод CDP") }
   if method == "TAIGA.beforeUnload" {
    let tab = p["tab"] as? String
    guard p["sessionId"] == nil, p["params"] == nil || p["params"] is [String: Any],
          p["tab"] == nil || tab?.isEmpty == false else {
     throw BrowserFailure(message: "Неверные параметры предупреждения о несохранённых данных.")
    }
    return try beforeUnloadCommand(tab: tab, p["params"] as? [String: Any] ?? [:])
   }
   if method == "TAIGA.addressShortcuts" {
    guard p["sessionId"] == nil, p["params"] == nil || p["params"] is [String: Any] else {
     throw BrowserFailure(message: "Неверные параметры адресной строки.")
    }
    return try await addressShortcutCommand(p["params"] as? [String: Any] ?? [:])
   }
   if method == "TAIGA.window" {
    let fields = p["params"] as? [String: Any] ?? [:]
    guard p["sessionId"] == nil, p["params"] == nil || p["params"] is [String: Any],
     Set(fields.keys).isSubset(of: ["x", "y", "width", "height", "fullscreen", "focus", "hide", "diagnostics"]) else {
     throw BrowserFailure(message: "Неверные параметры управления окном.")
    }
    return try await command(fields.merging(["action": "window"]) { _, value in value })
   }
   if method == "TAIGA.elements" {
    guard p["sessionId"] == nil, p["params"] == nil || p["params"] is [String: Any] else {
     throw BrowserFailure(message: "Передай tab и параметры работы с элементами.")
    }
    return try await elementsCommand(tab: id, p["params"] as? [String: Any] ?? [:])
   }
   if method == "TAIGA.media" { return try await mediaCommand(p["params"] as? [String: Any] ?? [:]) }
   if method == "TAIGA.pagePreferences" { return try pagePreferencesCommand(p["params"] as? [String: Any] ?? [:]) }
   if method == "TAIGA.pageZoom" {
    guard p["sessionId"] == nil, p["params"] == nil || p["params"] is [String: Any] else {
     throw BrowserFailure(message: "Неверные параметры масштаба страниц.")
    }
    return try await siteZoomSettingsCommand(p["params"] as? [String: Any] ?? [:])
   }
   if method == "TAIGA.appLinks" {
    guard p["sessionId"] == nil, p["params"] == nil || p["params"] is [String: Any] else {
     throw BrowserFailure(message: "Неверные параметры правил открытия приложений.")
    }
    return try appLinksCommand(p["params"] as? [String: Any] ?? [:])
   }
   if method == "TAIGA.searchEngines" { return try await searchEnginesCommand(p["params"] as? [String: Any] ?? [:]) }
   if method == "TAIGA.siteData" {
    var fields = p["params"] as? [String: Any] ?? [:]
    if fields["tab"] == nil { fields["tab"] = id }
    return try await siteDataCommand(fields)
   }
   if method == "TAIGA.developerTools" {
    try await preparePageForControl(id)
    let fields = p["params"] as? [String: Any] ?? [:]
    let operation = fields["operation"] as? String ?? "status"
    guard ["status", "show", "close", "inspect"].contains(operation) else { throw BrowserFailure(message: "Неизвестное действие инспектора") }
    if operation != "status" {
     let x = (fields["x"] as? Int32) ?? -1, y = (fields["y"] as? Int32) ?? -1
     guard TAEngineDeveloperTools(id, operation == "close" ? 2 : 1, x, y) else { throw BrowserFailure(message: "Инспектор этой страницы недоступен") }
    }
    return ["open": TAEngineHasDeveloperTools(id), "requested": operation != "status"]
   }
   guard method != "TAIGA.restoreNavigation" else { throw BrowserFailure(message: "Восстановление доступно через перенос вкладок") }
   guard method != "TAIGA.siteZoom" else { throw BrowserFailure(message: "Масштаб доступен через перенос настроек сайтов") }
   guard method != "TAIGA.discardInactive", method != "TAIGA.wakeDiscarded", method != "TAIGA.freezeInactive", method != "TAIGA.flushMemoryState" else {
    throw BrowserFailure(message: "Используй режим экономии памяти и выбор вкладки")
   }
   let params = p["params"] as? [String: Any] ?? [:], session = p["sessionId"] as? String
   if method == "Page.handleJavaScriptDialog", p["sessionId"] == nil,
      try handleNativeBeforeUnload(tab: id, params) { return [String: Any]() }
   if method == "TAIGA.translate" || method == "TAIGA.videoTranslation" {
    let page = method == "TAIGA.translate"
    let allowed: Set<String> = ["operation", page ? "source" : "mediaID"]
    let tab = p["tab"] as? String
    guard p["sessionId"] == nil, p["params"] == nil || p["params"] is [String: Any],
          p["tab"] == nil || tab?.isEmpty == false,
          Set(params.keys).isSubset(of: allowed), params.values.allSatisfy({ $0 is String }) else {
     throw BrowserFailure(message: "Неверные параметры перевода")
    }
    var fields = params
    fields["action"] = page ? "translate" : "video_translation"
    if let tab { fields["tab"] = tab }
    return try await command(fields)
   }
   if method == "TAIGA.threatProtection" {
    switch params["operation"] as? String ?? "status" {
    case "status": break
    case "refresh":
     guard threatProtection.canRefresh, threatProtection.enabled else { throw BrowserFailure(message: "Обновление списка угроз недоступно.") }
     threatProtection.refresh()
    case "dismiss":
     guard id == selected else { throw BrowserFailure(message: "Предупреждение доступно в активной вкладке.") }
     dismissThreatWarning()
    case "dismiss_download": threatProtection.dismissDownloadWarning()
    default: throw BrowserFailure(message: "Неизвестное действие защиты от угроз.")
    }
    return threatProtection.status
   }
   if let action = ["TAIGA.navigation": "tab_navigation", "TAIGA.sitePermissions": "site_permissions"][method] {
    var fields = params; fields["action"] = action
    if fields["tab"] == nil { fields["tab"] = id }
    return try await command(fields)
   }
   if let action = ["TAIGA.tabGroups": "groups", "TAIGA.taskManager": "tasks", "TAIGA.history": "history", "TAIGA.bookmarks": "bookmarks", "TAIGA.settings": "settings", "TAIGA.downloads": "downloads", "TAIGA.downloadSettings": "download_settings", "TAIGA.siteDefaults": "site_defaults", "TAIGA.readerSettings": "reader_settings", "TAIGA.fontSettings": "font_settings", "TAIGA.privateWindows": "private_windows"][method] {
    var fields = params; fields["action"] = action
    return try await command(fields)
   }
   if method == "TAIGA.pageTools" {
    try await preparePageForControl(id)
    let operation = params["operation"] as? String ?? "information"
    switch operation {
    case "ocr":
     guard let tab = tabs.first(where: { $0.id == id }) else { throw BrowserFailure(message: "Вкладка не найдена") }
     let content = try await recognizeVisiblePage(tab.instance)
     return try JSONSerialization.jsonObject(with: JSONEncoder().encode(content))
    case "article":
     guard let tab = tabs.first(where: { $0.id == id }) else { throw BrowserFailure(message: "Вкладка не найдена") }
     let content = try await pageSpeechText(tab.instance)
     return ["text": content.text, "title": content.title, "language": content.language]
    case "speech":
     guard let coordinator else { throw BrowserFailure(message: "Окно браузера недоступно") }
     let action = params["action"] as? String ?? "status"
     guard ["status", "prepare", "start", "pause", "resume", "stop"].contains(action) else { throw BrowserFailure(message: "Неизвестное действие озвучивания") }
     if action == "status" { return coordinator.speechStatus }
     guard id == selected else { throw BrowserFailure(message: "Выбери вкладку для озвучивания") }
     let speech = coordinator.speechController
     if let value = params["rate"] {
      guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), (0.75...1.5).contains(number.doubleValue), !speech.playing else { throw BrowserFailure(message: "Скорость: от 0.75 до 1.5 до начала воспроизведения") }
      speech.rate = number.doubleValue
     }
     switch action {
     case "prepare": try await speech.prepare()
     case "start": if !speech.hasText { try await speech.prepare() }; try speech.start()
     case "pause": speech.pause()
     case "resume": speech.resume()
     case "stop": speech.stop()
     default: break
     }
     return speech.status
    case "reader": guard id == selected else { throw BrowserFailure(message: "Выбери вкладку для режима чтения") }; toggleReader(); return ["requested": operation]
    case "pictureInPicture": guard id == selected else { throw BrowserFailure(message: "Выбери вкладку с видео") }; togglePictureInPicture(); return ["requested": operation]
    case "sound":
     guard let tab = tabs.first(where: { $0.id == id }), let muted = params["muted"] as? Bool else { throw BrowserFailure(message: "Укажи muted: true или false") }
     if tab.muted != muted { toggleTabSound(id) }
     return ["muted": tab.muted]
    case "capture":
     guard let tab = tabs.first(where: { $0.id == id }) else { throw BrowserFailure(message: "Вкладка не найдена") }
     let format = params["format"] as? String ?? "png"
     guard ["png", "mhtml", "pdf"].contains(format) else { throw BrowserFailure(message: "Формат: png, mhtml или pdf") }
     let kind: PageCaptureKind = format == "pdf" ? .pdf : format == "mhtml" ? .archive : params["fullPage"] as? Bool == true ? .fullPage : .visible
     var selection: ScreenshotRegion?
     if let region = params["region"] {
      guard format == "png", JSONSerialization.isValidJSONObject(region) else { throw BrowserFailure(message: "Область доступна для PNG: x, y, width и height от 0 до 1") }
      selection = try JSONDecoder().decode(ScreenshotRegion.self, from: JSONSerialization.data(withJSONObject: region))
      _ = try selection?.pixels(width: 1, height: 1)
     }
     var data = try await pageCaptureData(tab.instance, kind: kind)
     if let selection { data = try ScreenshotImage(data).png(selection) }
     return ["data": data.base64EncodedString(), "mimeType": format == "pdf" ? "application/pdf" : format == "mhtml" ? "multipart/related" : "image/png"]
    case "qrCode":
     guard let tab = tabs.first(where: { $0.id == id }), let url = URL(string: tab.url), let data = PageQRCode.png(for: url) else {
      throw BrowserFailure(message: "Для QR-кода нужна ссылка на сайт длиной до 2000 байт")
     }
     return ["data": data.base64EncodedString(), "mimeType": "image/png"]
    case "information":
     guard let data = TAEngineCopyPageInformation(id) else { throw BrowserFailure(message: "Страница недоступна") }
     defer { free(data) }
     return try JSONSerialization.jsonObject(with: Data(String(cString: data).utf8))
    default: throw BrowserFailure(message: "Неизвестное действие страницы")
    }
   }
   let hiddenSelection = id == selected && coordinator?.hiddenWindowSince != nil && current?.frozen == true
   let miniPage = miniAppPage(for: id)
   if (session == nil && ["Runtime.evaluate", "Page.captureScreenshot", "Accessibility.getFullAXTree"].contains(method)) ||
      (method != "Page.setWebLifecycleState" && (hiddenSelection || miniPage?.frozen == true || miniPage?.retainedDiscarded == true)) {
    try await preparePageForControl(id)
   } else { notePageUse() }
   let guardedRead = method == "Runtime.evaluate" && params["throwOnSideEffect"] as? Bool == true && params["userGesture"] as? Bool != true
   let refreshBackdrop = method.hasPrefix("Input.") || method == "Target.sendMessageToTarget" || (method == "Runtime.evaluate" && !guardedRead)
   defer { if refreshBackdrop && id == selected { coordinator?.pageBackdrop.refresh() } }
   switch method {
   case "Input.dispatchMouseEvent", "Input.dispatchTouchEvent", "Input.dispatchDragEvent",
        "Input.synthesizeScrollGesture", "Input.synthesizeTapGesture", "Input.synthesizePinchGesture":
    try await preparePointerInput(id)
   default: break
   }
   let lifecycleTab = method == "Page.setWebLifecycleState" && session == nil ? pageForControl(id) : nil
   let instance = lifecycleTab?.instance
   let result = try await devtools(id, method, params, sessionID: session)
   if let lifecycleTab, lifecycleTab.live, lifecycleTab.instance == instance, let state = params["state"] as? String {
    lifecycleTab.frozen = state == "frozen"
   }
   return result
  case "screenshot":
   try await preparePageForControl(id)
   return try await devtools(id, "Page.captureScreenshot", ["format": "png", "captureBeyondViewport": false])
  case "tab_navigation": return try await tabNavigationCommand(p)
  case "site_permissions": return try await sitePermissionsCommand(p)
  case "history":
   guard p["operation"] == nil || p["operation"] is String else { throw BrowserFailure(message: "Неверное действие истории") }
   let operation = p["operation"] as? String ?? "search"
   if operation == "closed" {
    return ["profile": profile, "private": AppConfiguration.isPrivate,
            "items": recentlyClosed.reversed().map { ["id": $0.id, "url": $0.url, "title": $0.title, "pinned": $0.pinned] as [String: Any] }]
   }
   if operation == "remove_closed" {
    guard let owner = p["profile"] as? String, let savedID = p["id"] as? String, !savedID.isEmpty else {
     throw BrowserFailure(message: "Нужны профиль и ID из списка закрытых вкладок")
    }
    try removeClosedTab(id: savedID, profile: owner)
    return ["removed": true, "profile": owner]
   }
   if operation == "reopen" {
    guard let owner = p["profile"] as? String, owner == profile else { throw BrowserFailure(message: "Нужен текущий профиль из списка закрытых вкладок") }
    guard let savedID = p["id"] as? String, !savedID.isEmpty,
          let tab = reopenClosedTab(id: savedID, profile: owner) else { throw BrowserFailure(message: "Закрытая вкладка уже восстановлена или недоступна") }
    return ["id": tab.id, "url": tab.url, "profile": profile]
   }
   if operation == "hide" { if library?.section == .history { dismissLibrary() }; return ["requested": true, "openRequested": false] }
   if operation == "show" {
    guard let coordinator, !isTransitioning, !closing, nativeSheet == nil, !coordinator.hasAttachedSheet else { throw BrowserFailure(message: "Заверши открытый диалог перед показом истории") }
    coordinator.historyAction()
    return ["requested": true, "openRequested": true]
   }
   if operation == "remove" {
    guard let id = p["removalID"] as? String, !id.isEmpty else { throw BrowserFailure(message: "Нужен removalID из результата поиска истории") }
    try await historySearch.remove(id); return ["removed": true]
   }
   guard operation == "search" else { throw BrowserFailure(message: "Неизвестное действие истории") }
   guard p["query"] == nil || p["query"] is String else { throw BrowserFailure(message: "Нужен текст запроса") }
   var limit = 30
   if let value = p["limit"] {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let count = Int(exactly: number.doubleValue), (1...200).contains(count) else { throw BrowserFailure(message: "Количество записей: целое число от 1 до 200") }
    limit = count
   }
   var since: Date?
   if let value = p["since"] {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite, (0...253_402_300_799_999).contains(number.doubleValue) else { throw BrowserFailure(message: "since: время Unix в миллисекундах") }
    since = Date(timeIntervalSince1970: number.doubleValue / 1000)
   }
   let entries = try await historySearch.search(p["query"] as? String ?? "", limit: limit, since: since)
   return ["items": entries.map(\.controlRow), "private": AppConfiguration.isPrivate]
  case "tasks":
   guard let manager = coordinator?.taskManager else { throw BrowserFailure(message: "Диспетчер задач недоступен") }
   switch p["operation"] as? String ?? "status" {
   case "status": break
   case "show": manager.show()
   case "close": manager.close()
   case "end":
    guard let id = p["id"] as? String else { throw BrowserFailure(message: "Укажи задачу") }
    manager.state.refresh(); manager.state.selected = id
    guard manager.state.current?.killable == true else { throw BrowserFailure(message: "Эту задачу нельзя завершить") }
    guard manager.state.endTask(id) else { throw BrowserFailure(message: manager.state.error) }
   default: throw BrowserFailure(message: "Неизвестное действие диспетчера задач")
   }
   return try manager.snapshot()
  case "groups":
   let operation = p["operation"] as? String ?? "status"
   if let id = p["id"], !(id is String) { throw BrowserFailure(message: "Неверный идентификатор группы") }
   let groupID = (p["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
   switch operation {
   case "status": break
   case "create", "update":
    let current = tabGroups.first(where: { $0.id == groupID })
    if operation == "update" && current == nil { throw BrowserFailure(message: "Группа не найдена") }
    guard let title = p["title"] as? String ?? current?.title else { throw BrowserFailure(message: "Укажи название группы") }
    _ = try saveTabGroup(id: operation == "update" ? groupID : nil, title: title, color: p["color"] as? String ?? current?.color ?? "blue")
   case "activate":
    guard groupID == nil || tabGroups.contains(where: { $0.id == groupID }) else { throw BrowserFailure(message: "Группа не найдена") }
    selectTabGroup(groupID)
   case "move_tab": try moveTab(id, into: groupID)
   case "remove":
    guard let groupID, tabGroups.contains(where: { $0.id == groupID }) else { throw BrowserFailure(message: "Группа не найдена") }
    removeTabGroup(groupID)
   default: throw BrowserFailure(message: "Неизвестное действие группы")
   }
   return ["groups": tabGroups.map { group in ["id": group.id, "title": group.title, "color": group.color, "tabs": tabs.filter { $0.groupID == group.id }.count] as [String: Any] }, "activeGroup": activeGroup ?? ""]
  case "settings":
   var fields = p.filter { !["action", "operation", "requiredBundle"].contains($0.key) }
   let section = fields.removeValue(forKey: "section")
   let operation = p["operation"] as? String ?? (fields.isEmpty ? "status" : "update")
   guard ["status", "update", "show", "hide"].contains(operation), p["operation"] == nil || p["operation"] is String,
    operation == "update" || fields.isEmpty, section == nil || operation == "show" else { throw PreferencesError(message: "Неверное действие настроек") }
   if let section {
    guard let text = section as? String, let page = SettingsPage(rawValue: text) else { throw PreferencesError(message: "Неизвестный раздел настроек") }
    settingsSection = page.rawValue; settingsRoute = UUID()
   }
   if operation == "update" { try await applyPreferences(fields) }
   if operation == "show" { coordinator?.showSettings() }
   if operation == "hide" {
    guard settingsWindow?.attachedSheet == nil else { throw PreferencesError(message: "Заверши открытый диалог настроек") }
    settingsWindow?.hideBrowserPanel()
   }
   return try JSONSerialization.jsonObject(with: JSONEncoder().encode(preferences))
  case "download_settings":
   let operation = p["operation"] as? String ?? "status"
   let fields = p.filter { !["action", "operation", "requiredBundle"].contains($0.key) }
   guard ["status", "update"].contains(operation), p["operation"] == nil || p["operation"] is String,
    operation == "update" || fields.isEmpty else { throw BrowserFailure(message: "Неверное действие настроек загрузок") }
   let value = try await downloadPreferences(fields)
   return ["directory": value.directory, "askWhereToSave": value.askWhereToSave, "canChangeDirectory": value.canChangeDirectory, "canChangePrompt": value.canChangePrompt]
  case "font_settings":
   let operation = p["operation"] as? String ?? "status"
   guard p["operation"] == nil || p["operation"] is String,
    ["status", "update"].contains(operation), Set(p.keys).isSubset(of: ["action", "operation", "requiredBundle", "key", "value"]) else { throw BrowserFailure(message: "Неверное действие настроек шрифтов") }
   if operation == "update" {
    guard let text = p["key"] as? String, let key = PageFontKey(rawValue: text), let value = p["value"] as? NSNumber,
     CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite, value.doubleValue.rounded() == value.doubleValue,
     (Double(key.range.lowerBound)...Double(key.range.upperBound)).contains(value.doubleValue) else { throw BrowserFailure(message: "Нужен допустимый целый размер шрифта") }
    return try pageFontPreferences(key: key, value: value.intValue).controlRow
   }
   guard p["key"] == nil, p["value"] == nil else { throw BrowserFailure(message: "Изменение размера требует update") }
   return try pageFontPreferences().controlRow
  case "reader_settings":
   let operation = p["operation"] as? String ?? "status"
   let fields = p.filter { !["action", "operation", "requiredBundle"].contains($0.key) }
   guard p["operation"] == nil || p["operation"] is String,
    ["status", "update"].contains(operation), operation == "update" || fields.isEmpty else { throw BrowserFailure(message: "Неверное действие настроек чтения") }
   var value = try readerPreferences()
   if operation == "update" { value = try value.applying(fields); try saveReaderPreferences(value) }
   return try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
  case "site_defaults":
   let operation = p["operation"] as? String ?? "status"
   guard p["operation"] == nil || p["operation"] is String,
    Set(p.keys).isSubset(of: ["action", "operation", "requiredBundle", "key", "value"]),
    ["status", "update"].contains(operation) else { throw BrowserFailure(message: "Неверное действие настроек сайтов") }
   let values: [String: SiteDefaultValue]
   if operation == "update" {
    guard let name = p["key"] as? String, let key = SiteDefaultKey(rawValue: name),
     let text = p["value"] as? String, let value = SiteDefaultValue(rawValue: text) else { throw BrowserFailure(message: "Нужно правило сайта и его значение") }
    values = try siteDefaults(key: key, value: value)
   } else {
    guard p["key"] == nil, p["value"] == nil else { throw BrowserFailure(message: "Изменение правила требует update") }
    values = try siteDefaults()
   }
   return values.mapValues(\.rawValue)
  case "miniapps": return try miniAppCommand(p)
  case "chat":
   let operation = p["operation"] as? String ?? "status"
   guard ["status", "open", "close"].contains(operation), p["operation"] == nil || p["operation"] is String else { throw BrowserFailure(message: "Неверное действие панели ChatGPT") }
   if operation != "status" {
    guard !isTransitioning else { throw BrowserFailure(message: "Дождись смены профиля") }
    if chatOpen != (operation == "open") { toggleChat() }
   }
   return ["open": chatOpen, "live": panelLive, "tab": "panel-\(profile)", "profile": profile] as [String: Any]
  case "extensions":
   let operation = p["operation"] as? String ?? "status"
   if operation == "check_updates" {
    let snapshot = try await checkExtensionUpdates()
    return ["profile": snapshot.profile,
            "updates": try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot.items))] as [String: Any]
   }
   if ["install", "install_status", "cancel_install"].contains(operation) { return try extensionPackageCommand(p) }
   guard ["status", "action"].contains(operation) else { throw BrowserFailure(message: "Неизвестное действие расширений") }
   if p["operation"] as? String == "action" {
    guard let extensionID = p["id"] as? String else { throw BrowserFailure(message: "Нужен ID расширения") }
    try await invokeExtension(extensionID); return ["invoked": extensionID]
   }
   let catalog = try await refreshInstalledExtensions()
   return ["available": engine.usesPersistentExtensions && extensionsReady, "loading": extensionsLoading, "extensions": try JSONSerialization.jsonObject(with: JSONEncoder().encode(catalog))] as [String: Any]
  case "import_extensions":
   let source = try SessionImportStore.importSource(p, description: "папке профиля")
   await importExtensions(from: source)
   return ["status": status]
  case "authorize_update":
   let job: UpdateAuthorization
   if let path = p["path"] as? String { job = try updateAuthorizer.start(path: path) }
   else if let current = updateAuthorizer.current { job = current }
   else { throw BrowserFailure(message: "Проверка обновления ещё не запускалась") }
   return try JSONSerialization.jsonObject(with: JSONEncoder().encode(job))
  case "window":
   guard let coordinator else { throw BrowserFailure(message: "Окно недоступно") }
   let window = coordinator.window
   if let hide = p["hide"] {
    guard let flag = hide as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
     throw BrowserFailure(message: "Параметр hide должен быть логическим значением.")
    }
    if flag.boolValue {
     guard p["focus"] as? Bool != true, ["x", "y", "width", "height", "fullscreen"].allSatisfy({ p[$0] == nil }) else {
      throw BrowserFailure(message: "Скрывай окно отдельной командой.")
     }
     guard coordinator.canRunBrowserCommands, !isTransitioning, !closing else {
      throw BrowserFailure(message: "Сначала закончи действие в открытом окне.")
     }
     NSApp.hide(nil)
     return try await command(["action": "geometry", "diagnostics": p["diagnostics"] as? Bool ?? false])
    }
   }
   var frame = window.frame
   if let x = p["x"] as? Double { frame.origin.x = x }
   if let y = p["y"] as? Double { frame.origin.y = y }
   if let width = p["width"] as? Double { frame.size.width = min(10000, max(window.minSize.width, width)) }
   if let height = p["height"] as? Double { frame.size.height = min(10000, max(window.minSize.height, height)) }
   guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy({ $0.isFinite }) else { throw BrowserFailure(message: "Некорректный размер окна") }
   if frame != window.frame { window.setFrame(frame, display: true) }
   coordinator.layout()
   if let full = p["fullscreen"] as? Bool { coordinator.setBrowserFullscreen(full) }
   if p["focus"] as? Bool == true {
    let owner = profile, generation = engineControlGeneration
    if window.isMiniaturized { window.deminiaturize(nil) }
    if NSApp.isHidden { NSApp.unhideWithoutActivation() }
    if !NSApp.isActive { try await requestApplicationForeground() }
    else { NSApp.activate() }
    guard profile == owner, engineControlGeneration == generation, !isTransitioning,
          !closing, self.coordinator?.window === window else {
     throw BrowserFailure(message: "Состояние браузера изменилось. Повтори команду для текущего окна.")
    }
    let focused = NSApp.keyWindow
    var root = focused
    while let parent = root?.parent { root = parent }
    if !coordinator.canRunBrowserCommands {
     focused?.makeKeyAndOrderFront(nil)
    } else if let focused, focused.isVisible, root === window {
     // Raising the parent instead would blur the page and suppress native
     // autofill or its nested dialogs, despite document.hasFocus() being true.
     focused.makeKeyAndOrderFront(nil)
    } else { window.makeKeyAndOrderFront(nil) }
    coordinator.layout()
   }
   return try await command(["action": "geometry", "diagnostics": p["diagnostics"] as? Bool ?? false])
  #if TAIGA_TEST_START_INPUT
  case "test_start_input": return try exerciseStartPage(p, in: coordinator?.window)
  #endif
  case "geometry":
   guard let window = coordinator?.window else { return [:] as [String: Any] }
   func rect(_ r: NSRect) -> [String: Double] { ["x": r.minX, "y": r.minY, "width": r.width, "height": r.height] }
   var result: [String: Any] = ["window": rect(window.frame), "chromeHeight": chromeHeight, "surfaces": (window.childWindows ?? []).filter { $0.isVisible && TAEngineOwnsSurface(Unmanaged.passUnretained($0).toOpaque()) }.map { rect($0.frame) }, "keychainUIBlocked": TAEngineKeychainUIBlocked(), "visible": window.isVisible, "movable": window.isMovable, "downloadsWindow": [String: Int](), "library": library?.section.rawValue ?? "", "libraryAnchor": library?.anchor.rawValue ?? "", "fullscreen": window.styleMask.contains(.fullScreen), "key": window.isKeyWindow, "appActive": NSApp.isActive, "keyWindow": NSApp.keyWindow?.title ?? "", "modalWindow": NSApp.modalWindow?.title ?? "", "sheet": window.attachedSheet?.title ?? ""] as [String: Any]
   result["appHidden"] = NSApp.isHidden
   if p["diagnostics"] as? Bool == true {
    result["threatWarningVisible"] = window.isVisible && current?.blockedHost != nil && coordinator?.newtab.isHidden == false
    result["downloadDockBadge"] = NSApp.dockTile.badgeLabel ?? ""
    result["modelSheetOpen"] = nativeSheet != nil
    result["attachedSheetOpen"] = coordinator?.hasAttachedSheet ?? false
    result["modalWindowOpen"] = NSApp.modalWindow != nil
    result["miniaturized"] = window.isMiniaturized
    result["pageFullscreen"] = coordinator?.isPageFullscreen ?? false
    result["toolbarBackdrop"] = coordinator?.pageBackdrop.diagnostics ?? [:]
    if Bundle.main.bundleIdentifier == "app.taiga.browser.dev" {
     result["railOffsetX"] = coordinator?.appRail.frame.minX ?? 0
     result["panelSprings"] = NSApp.windows.filter(\.isVisible).compactMap { window -> [String: Any]? in
      guard let layer = window.contentView?.layer, layer.animation(forKey: BrowserMotion.key) != nil else { return nil }
      let transform = layer.presentation()?.transform ?? CATransform3DIdentity
      return ["number": window.windowNumber, "scale": transform.m11, "x": transform.m41, "y": transform.m42]
     }
     result["panelReturns"] = NSApp.windows.filter(\.isVisible).compactMap { window -> [String: Any]? in
      guard let layer = window.returnLayer, layer.animation(forKey: BrowserMotion.returnKey) != nil,
            let current = layer.presentation() else { return nil }
      let scale = current.transform.m11
      let frame = window.frame
      let x = frame.minX + layer.position.x + current.transform.m41 + (0.5 - layer.anchorPoint.x) * layer.bounds.width * scale
      let sign: CGFloat = layer.superlayer?.isGeometryFlipped == true ? -1 : 1
      let y = frame.midY + sign * (layer.position.y - frame.height / 2 + current.transform.m42 + (0.5 - layer.anchorPoint.y) * layer.bounds.height * scale)
      return ["number": window.windowNumber, "scale": scale, "opacity": current.opacity,
              "x": x, "y": y, "passThrough": window.ignoresMouseEvents,
              "live": TAEngineOwnsSurface(Unmanaged.passUnretained(window).toOpaque())]
     }
     result["reduceMotion"] = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    result["nativeWindows"] = NSApp.windows.map { item in
     ["number": item.windowNumber, "parent": item.parent?.windowNumber ?? -1, "visible": item.isVisible, "occluded": !item.occlusionState.contains(.visible), "key": item.isKeyWindow, "main": item === window, "ownedSurface": TAEngineOwnsSurface(Unmanaged.passUnretained(item).toOpaque()), "level": item.level.rawValue, "style": item.styleMask.rawValue, "frame": rect(item.frame), "content": item.contentView.map { rect($0.frame) } ?? [:], "class": NSStringFromClass(type(of: item)), "frameClass": item.contentView?.superview.map { NSStringFromClass(type(of: $0)) } ?? ""] as [String: Any]
    }
   }
   return result
  case "quit": DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.quit() }; return ["requested": true]
  case "status": return ["version": "0.1.0", "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "", "engine": "TAIGA", "profile": profile, "tabs": tabs.count, "message": status, "profileLockVersion": 1, "private": AppConfiguration.isPrivate, "privateContext": TAEngineIsPrivateContext(profile)]
  default: throw BrowserFailure(message: "Неизвестная команда: \(action)")
  }
 }
}
