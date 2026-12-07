import Foundation
import AppKit
import NaturalLanguage
import UniformTypeIdentifiers

let videoTranslationControlsScript = Bundle.main.url(forResource: "video-translation-controls", withExtension: "js")
 .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

private struct VideoOverlayCandidate {
 let state: [String: Any]
 let context: Int
 let sessionID: String?

 var priority: Int { state["priority"] as? Int ?? 0 }
 var area: Double { state["area"] as? Double ?? 0 }
 func outranks(_ other: VideoOverlayCandidate) -> Bool {
  priority > other.priority || (priority == other.priority && area > other.area)
 }
}

extension BrowserModel {
 func videoTranslation(_ operation: String = "status", tab requestedTab: BrowserTab? = nil, mediaID: String? = nil) async throws -> [String: Any] {
  let reference = try mediaID.map(mediaReference)
  let tab = reference.flatMap { reference in tabs.first { $0.instance == reference.instance } } ?? requestedTab ?? current
  guard let tab, reference == nil || reference?.instance == tab.instance,
        requestedTab == nil || requestedTab === tab, tab.live, !tab.isNewTab, !isTransitioning, !closing,
        closeCoordinator.intents[tab.instance] == nil else { throw BrowserFailure(message: "Сначала открой страницу с видео") }
  if operation == "status" && tab.frozen { throw BrowserFailure(message: "Вкладка спит. Открой её, чтобы проверить перевод видео.") }
  if operation != "status" && current !== tab { select(tab.id) }
  tab.lastUsed = Date()
  let instance = tab.instance, owner = profile, revision = tab.navigationRevision, selection = selectionRequest
  guard let source = videoTranslationControlsScript else { throw BrowserFailure(message: "Не найден модуль перевода видео") }
  func validate() throws {
   try Task.checkCancellation()
   guard profile == owner, tab.live, !isTransitioning, !closing, tab.instance == instance,
    tabs.contains(where: { $0 === tab }), closeCoordinator.intents[instance] == nil,
    tab.navigationRevision == revision,
    (operation == "status" ? !tab.frozen : current?.instance == instance && selectionRequest == selection) else {
    throw BrowserFailure(message: "Вкладка изменилась во время перевода видео")
   }
  }
  func run(_ command: [String: String], context: Int, sessionID: String?, userGesture: Bool = false) async throws -> [String: Any]? {
   try validate()
   let args = String(decoding: try JSONSerialization.data(withJSONObject: command), as: UTF8.self)
   let state = try await evaluate("(\(source))().run(\(args))", tab: tab.id, contextID: context, sessionID: sessionID, userGesture: userGesture)
   try validate()
   return state as? [String: Any]
  }
  func scan(_ action: String) async throws -> ([String: Any]?, [BrowserFrameDocument]) {
   let token = UUID().uuidString
   func probe(_ frameID: String, sessionID: String? = nil) async throws -> VideoOverlayCandidate? {
    let world = try await devtools(tab.id, "Page.createIsolatedWorld", [
     "frameId": frameID, "worldName": "TAIGA Video Translation",
    ], sessionID: sessionID, timeout: 2)
    try validate()
    guard let context = world["executionContextId"] as? Int else { return nil }
    var command = ["operation": "probe"]
    if action != "status" { command["token"] = token }
    guard let state = try await run(command, context: context, sessionID: sessionID) else { return nil }
    return VideoOverlayCandidate(state: state, context: context, sessionID: sessionID)
   }

   let tree = try await devtools(tab.id, "Page.getFrameTree", timeout: 3)
   try validate()
   let root = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any]
   guard let rootID = root?["id"] as? String else { return (nil, []) }
   var best = try await probe(rootID)
   var documents: [BrowserFrameDocument] = []
   // A visible playing video in the main document is already a good target.
   // A paused or hidden main player must compete with the embedded players.
   if best?.priority != 2 {
    documents = try await frameDocuments(tab, validate: validate).documents
    for document in documents where document.frameID != rootID {
     let candidate = try? await probe(document.frameID, sessionID: document.sessionID)
     try validate()
     if let candidate, best.map(candidate.outranks) ?? true { best = candidate }
    }
   }
   guard let best else { return (nil, documents) }
   if action == "status" {
    var state = best.state
    state.removeValue(forKey: "priority"); state.removeValue(forKey: "area")
    return (state, documents)
   }
   guard let state = try await run(["operation": action, "token": token], context: best.context,
                                   sessionID: best.sessionID, userGesture: true) else {
    throw BrowserFailure(message: "Проигрыватель изменился. Выбери видео ещё раз.")
   }
   return (state, documents)
  }

  let initialOverlay: [String: Any]?
  let documents: [BrowserFrameDocument]
  if let reference {
   guard reference.navigationRevision == revision,
         let state = try await run(["operation": operation, "key": reference.key], context: reference.context,
                                   sessionID: reference.sessionID, userGesture: operation != "status") else {
    throw BrowserFailure(message: "Перевод для этого проигрывателя сейчас недоступен. Обнови панель.")
   }
   initialOverlay = state; documents = []
  } else {
   (initialOverlay, documents) = try await scan(operation)
  }
  var overlay = initialOverlay
  if overlay == nil, operation != "status", operation != "original",
     try await retryUnavailableDzenFrame(tab, documents: documents, validate: validate) {
   let clock = ContinuousClock(), deadline = ContinuousClock().now.advanced(by: .seconds(6))
   while clock.now < deadline {
    try await Task.sleep(for: .milliseconds(200))
    try validate()
    let ready = (try? await scan("status"))?.0
    try validate()
    guard let ready else { continue }
    // The rebuilt player may have already requested translation on startup.
    let state = ready["status"] as? String
    if operation == "translate", state == "success" || state == "loading" || ready["loading"] as? String == "true" {
     overlay = ready
    } else {
     overlay = try await scan(operation).0
    }
    break
   }
  }
  guard let state = overlay else {
   throw BrowserFailure(message: "Включи воспроизведение видео и дождись кнопки перевода. Этот сайт также может не поддерживаться.")
  }
  return state
 }
 private func retryUnavailableDzenFrame(_ tab: BrowserTab, documents: [BrowserFrameDocument], validate: () throws -> Void) async throws -> Bool {
  func onHTTPS(_ url: URL) -> Bool {
   url.scheme == "https" && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
  }
  guard let address = URL(string: tab.url), onHTTPS(address), ["yandex.ru", "yandex.kz"].contains(address.host ?? ""),
        address.path.range(of: #"^/video/preview/[0-9]+/?$"#, options: .regularExpression) != nil else { return false }
  for child in documents where onHTTPS(child.url) && ["dzen.ru", "static.dzeninfra.ru"].contains(child.url.host ?? "") {
   guard let parent = documents.first(where: { $0.frameID == child.parentID }), onHTTPS(parent.url),
         parent.url.host == "yandex-video.naydex.net" ||
          (parent.url.host == "yastatic.net" && parent.url.path.hasPrefix("/video-player/")) else { continue }
   let childWorld = try? await devtools(tab.id, "Page.createIsolatedWorld", [
    "frameId": child.frameID, "worldName": "TAIGA Video Translation",
   ], sessionID: child.sessionID, timeout: 2)
   try validate()
   guard let childContext = childWorld?["executionContextId"] as? Int else { continue }
   let failed = try? await translationEvaluate("performance.getEntriesByType('navigation')[0]?.responseStatus === 404",
                                                tab: tab.id, context: childContext, sessionID: child.sessionID)
   try validate()
   guard failed as? Bool == true else { continue }
   let frameRevision = tab.translationFrameRevision
   let frameOwner = try? await devtools(tab.id, "DOM.getFrameOwner", ["frameId": child.frameID],
                                        sessionID: parent.sessionID, timeout: 2)
   try validate()
   guard let node = frameOwner?["backendNodeId"] as? Int else { continue }
   let parentWorld = try? await devtools(tab.id, "Page.createIsolatedWorld", [
    "frameId": parent.frameID, "worldName": "TAIGA Video Translation",
   ], sessionID: parent.sessionID, timeout: 2)
   try validate()
   guard let parentContext = parentWorld?["executionContextId"] as? Int else { continue }
   let group = "taiga-dzen-" + UUID().uuidString
   let resolved = try? await devtools(tab.id, "DOM.resolveNode", [
    "backendNodeId": node, "executionContextId": parentContext, "objectGroup": group,
   ], sessionID: parent.sessionID, timeout: 2)
   defer {
    Task { [weak self] in
     _ = try? await self?.devtools(tab.id, "Runtime.releaseObjectGroup", ["objectGroup": group], sessionID: parent.sessionID, timeout: 2)
    }
   }
   try validate()
   guard frameRevision == tab.translationFrameRevision,
         let object = (resolved?["object"] as? [String: Any])?["objectId"] as? String else { continue }
   let action = """
   function() {
    if (!(this instanceof HTMLIFrameElement) || !this.isConnected || !('credentialless' in this) || this.credentialless) return false;
    const url = new URL(this.src);
    if (url.origin !== 'https://dzen.ru' || url.username || url.password || url.hash ||
        !/^\\/embed\\/[A-Za-z0-9_-]{8,32}\\/?$/.test(url.pathname) ||
        [...url.searchParams].some(([key, value]) => key !== 'autoplay' || !['0', '1'].includes(value))) return false;
    const parent = this.parentNode, next = this.nextSibling;
    this.remove();
    this.credentialless = true;
    parent.insertBefore(this, next);
    return true;
   }
   """
   let reply = try? await devtools(tab.id, "Runtime.callFunctionOn", [
    "objectId": object, "functionDeclaration": action, "returnByValue": true,
   ], sessionID: parent.sessionID, timeout: 2)
   try validate()
   if (reply?["result"] as? [String: Any])?["value"] as? Bool == true { return true }
  }
  return false
 }
 func showVideoTranslation() { Task { do { _ = try await videoTranslation("menu") } catch { status = error.localizedDescription } } }
 func chooseExtension() {
  let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "Выбери папку расширения с manifest.json"
  panel.begin { [weak self] response in guard let self, response == .OK, let url = panel.url else { return }; Task { await self.installExtension(url) } }
 }
 func installExtension(_ folder: URL) async {
  do {
   guard !isTransitioning, !historyImportBusy, !extensionPackageBusy, !extensionsLoading,
    !engine.usesPersistentExtensions || extensionsReady else { throw BrowserFailure(message: "Дождись готовности профиля и завершения текущей установки") }
   let folder = folder.standardizedFileURL.resolvingSymlinksInPath()
   guard let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any], manifest["manifest_version"] as? Int == 3 else { throw BrowserFailure(message: "Нужно расширение Manifest V3") }
   if let key = manifest["key"] as? String, ExtensionIdentity.fromPublicKey(key) == ExtensionIdentity.bundledVideoTranslatorID { throw BrowserFailure(message: "Встроенный перевод видео обновляется вместе с TAIGA") }
   var paths: [String] = read("extensions.json") ?? []; paths.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() == folder }; paths.append(folder.path); write(paths, "extensions.json")
   if engine.usesPersistentExtensions && extensionsReady && !isTransitioning {
    status = "Загрузка расширения…"; extensionsLoading = true; await bootstrapExtensions(explicitSources: [folder.path])
    if status == "Загрузка расширения…" { status = "Расширение установлено" }
   } else { status = "Расширение добавлено. Перезапусти TAIGA для загрузки." }
  } catch { status = "Расширение: \(error.localizedDescription)" }
 }
 func importExtensions() async {
  do {
   guard !isTransitioning, !closing, !historyImportBusy, !extensionPackageBusy, !extensionsLoading,
         !engine.usesPersistentExtensions || extensionsReady
   else { throw BrowserFailure(message: "Дождись готовности профиля и завершения текущей операции") }
   extensionsLoading = true
   defer {
    extensionsLoading = false
    if let operation = deferredCloseOperation { deferredCloseOperation = nil; requestTransition(operation) }
   }
   let yandex = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Yandex/YandexBrowser/Default")
   let destination = directory.appendingPathComponent("Extensions", isDirectory: true)
   let registry = directory.appendingPathComponent("extensions.json")
   status = "Перенос расширений…"
   let result = try await Task.detached(priority: .utility) {
    let sources: [String]
    do { sources = try JSONDecoder().decode([String].self, from: Data(contentsOf: registry)) }
    catch let error as CocoaError where error.code == .fileReadNoSuchFile { sources = [] }
    let result = try YandexExtensionImport.stage(profile: yandex, destination: destination, sources: sources)
    if result.sources != sources {
     try writePrivateProfileData(JSONEncoder().encode(result.sources), to: registry)
    }
    return result
   }.value
   status = "Подготовлено \(result.changed) · Без изменений \(result.unchanged)"
   if result.failed > 0 { status += " · Не удалось перенести \(result.failed)" }
   if result.changed > 0 { status += ". Перезапусти TAIGA для загрузки расширений." }
  } catch { status = "Перенос расширений: \(error.localizedDescription)" }
 }
}
