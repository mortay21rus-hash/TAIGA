import AppKit
import SwiftUI
import Observation

/// Selection state lives in an isolated JS world. Only explicit, trusted toolbar
/// actions cross the native binding; merely selecting never transmits the text.
@MainActor @Observable final class TextEditingController {
 struct Capture {
  let instance: BrowserInstance
  let profile: String
  let context: Int
  let session: String?
  let token: String
  let editable: Bool
  let originalText: String
 }
 private final class Bridge {
  let profile: String
  let nonce = UUID().uuidString
  var world: String { "TAIGA Text Tools " + nonce }
  var installed: Set<String> = []
  var scripts: [String: String] = [:]
  var contexts: [String: Set<Int>] = [:]
  var sessions: [String: String] = [:]
  var installing = false
  var pendingInstall = false
  var deferred = false
  init(_ profile: String) { self.profile = profile }
 }
 weak var model: BrowserModel?
 var text = ""
 var message = ""
 var improving = false
 var preferences: TextToolsPreferences
 @ObservationIgnored private var capture: Capture?
 @ObservationIgnored private var bridges: [BrowserInstance: Bridge] = [:]
 @ObservationIgnored private var rewriteTask: Task<Void, Never>?
 @ObservationIgnored private var revision = UUID()
 private let binding = "__taigaTextToolsBridge"
 init(model: BrowserModel) { self.model = model; preferences = model.read("text-tools.json") ?? .init() }
 var state: [String: Any] {
  ["open": capture != nil, "text": text, "busy": improving, "message": message,
   "inline": true, "nativeSpelling": true, "spellingProvider": "chatgpt", "temporaryChat": true, "editable": capture?.editable ?? false,
   "hiddenWorker": model?.miniAppPages["__writer"]?.live == true]
 }
 private func quoted<T: Encodable>(_ value: T) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
 private func validate(_ value: Capture) throws {
  guard let model, model.profile == value.profile, !model.isTransitioning,
        model.liveInstances.contains(value.instance), let bridge = bridges[value.instance],
        bridge.profile == value.profile, bridge.contexts[value.session ?? ""]?.contains(value.context) == true else {
   throw BrowserFailure(message: "Страница изменилась. Выдели текст заново.")
  }
 }
 private func config(_ bridge: Bridge) -> [String: Any] {
  ["nonce": bridge.nonce, "binding": binding, "enabled": preferences.enabled,
   "hiddenUntil": (preferences.hiddenUntil?.timeIntervalSince1970 ?? 0) * 1000,
   "excludedHosts": Array(preferences.excludedHosts)]
 }
 private func script(_ bridge: Bridge) throws -> String {
  guard let tools = Bundle.main.url(forResource: "text-tools", withExtension: "js"),
        let factory = Bundle.main.url(forResource: "text-editor", withExtension: "js") else { throw BrowserFailure(message: "Модуль работы с текстом не найден") }
  let configuration = String(decoding: try JSONSerialization.data(withJSONObject: config(bridge)), as: UTF8.self)
  return "(()=>{const start=()=>{(\(try String(contentsOf: tools, encoding: .utf8)))(\(configuration),\(try String(contentsOf: factory, encoding: .utf8)));};if(document.documentElement)start();else document.addEventListener('DOMContentLoaded',start,{once:true});})()"
 }
 private func bridge(for instance: BrowserInstance) -> Bridge {
  if let b = bridges[instance], b.profile == model?.profile { return b }
  let b = Bridge(model?.profile ?? ""); bridges[instance] = b; return b
 }
 /// Native parent chains constrain OOP targets to this page and profile.
 private func documents(_ instance: BrowserInstance, bridge: Bridge) async throws -> [(String, String?)] {
  guard let model else { throw CancellationError() }
  let root = try await model.devtools(instance.id, "Page.getFrameTree")
  var frames: [(String, String?)] = []
  func collect(_ tree: [String: Any], session: String? = nil) {
   if let frame = tree["frame"] as? [String: Any], let id = frame["id"] as? String, !frames.contains(where: { $0.0 == id }) { frames.append((id, session)) }
   for child in tree["childFrames"] as? [[String: Any]] ?? [] { collect(child, session: session) }
  }
  if let tree = root["frameTree"] as? [String: Any] { collect(tree) }
  let info = try await model.devtools(instance.id, "Target.getTargetInfo")
  let context = (info["targetInfo"] as? [String: Any])?["browserContextId"] as? String
  let targets = try await model.devtools(instance.id, "Target.getTargets")
  var children = (targets["targetInfos"] as? [[String: Any]] ?? []).filter {
   $0["type"] as? String == "iframe" && context != nil && $0["browserContextId"] as? String == context
  }
  while let i = children.firstIndex(where: { target in frames.contains { $0.0 == (target["parentFrameId"] as? String ?? target["parentId"] as? String ?? "") } }) {
   let child = children.remove(at: i)
   guard let id = child["targetId"] as? String else { continue }
   let session: String
   if let retained = bridge.sessions[id] { session = retained }
   else {
    let response = try await model.devtools(instance.id, "Target.attachToTarget", ["targetId": id, "flatten": true])
    guard let value = response["sessionId"] as? String else { continue }; session = value; bridge.sessions[id] = value
   }
   if let response = try? await model.devtools(instance.id, "Page.getFrameTree", sessionID: session), let tree = response["frameTree"] as? [String: Any] { collect(tree, session: session) }
  }
  return frames
 }
 private func dormant(_ instance: BrowserInstance) -> Bool {
  model?.tabs.contains { $0.instance == instance && ($0.frozen || $0.retainedDiscarded) } == true
 }
 func resumeDeferred(_ instance: BrowserInstance) {
  guard let bridge = bridges[instance], bridge.deferred else { return }
  bridge.deferred = false; install(instance)
 }
 func install(_ instance: BrowserInstance) {
  guard let model, !model.isTransitioning, !instance.id.hasPrefix("writer-"), !instance.id.hasPrefix("engine-"), model.liveInstances.contains(instance) else { return }
  bridges = bridges.filter { model.liveInstances.contains($0.key) }
  let bridge = bridge(for: instance)
  if dormant(instance) { bridge.deferred = true; return }
  if bridge.installing { bridge.pendingInstall = true; return }
  bridge.installing = true
  Task {
   defer { bridge.installing = false }
   repeat {
    bridge.pendingInstall = false
    // A cross-process iframe target may be published just after frameAttached.
    try? await Task.sleep(for: .milliseconds(150))
    // Background UI bookkeeping must not invalidate the memory inspector's
    // in-flight protocol guard or wake a page it has just discarded/frozen.
    while model.isTrimmingMemory && model.current?.instance != instance &&
          model.liveInstances.contains(instance) && !model.isTransitioning {
     try? await Task.sleep(for: .milliseconds(25))
    }
    if dormant(instance) { bridge.deferred = true; break }
    do { try await installNow(instance, bridge: bridge) } catch { /* Navigation can replace a document while it is being attached. */ }
   } while bridge.pendingInstall && model.liveInstances.contains(instance) && model.profile == bridge.profile
  }
 }
 private func installNow(_ instance: BrowserInstance, bridge: Bridge) async throws {
  guard let model, !model.isTransitioning, !dormant(instance), model.liveInstances.contains(instance), model.profile == bridge.profile else { throw CancellationError() }
  let source = try script(bridge), docs = try await documents(instance, bridge: bridge)
  for (frame, session) in docs {
   let key = session ?? ""
   guard model.liveInstances.contains(instance), model.profile == bridge.profile else { throw CancellationError() }
   if !bridge.installed.contains(key) {
    _ = try await model.devtools(instance.id, "Runtime.enable", sessionID: session)
    _ = try await model.devtools(instance.id, "Page.enable", sessionID: session)
    _ = try await model.devtools(instance.id, "Runtime.addBinding", ["name": binding, "executionContextName": bridge.world], sessionID: session)
    let added = try await model.devtools(instance.id, "Page.addScriptToEvaluateOnNewDocument", ["source": source, "worldName": bridge.world], sessionID: session)
    bridge.scripts[key] = added["identifier"] as? String
    bridge.installed.insert(key)
   }
   let world = try await model.devtools(instance.id, "Page.createIsolatedWorld", ["frameId": frame, "worldName": bridge.world], sessionID: session)
   if let context = world["executionContextId"] as? Int {
    bridge.contexts[key, default: []].insert(context)
    _ = try await model.evaluate(source, tab: instance.id, contextID: context, sessionID: session)
   }
  }
 }
 func receive(_ event: [String: Any]) -> Bool {
  guard event["event"] as? String == "devtools_event", let id = event["tab"] as? String,
        let generation = event["generation"] as? String, let method = event["method"] as? String,
        let payload = event["payload"] as? String, payload.utf8.count <= 65536,
        let data = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return false }
  let instance = BrowserInstance(id: id, generation: generation)
  guard let bridge = bridges[instance], model?.liveInstances.contains(instance) == true, model?.profile == bridge.profile else { return false }
  let session = event["sessionId"] as? String, key = session ?? ""
  if method == "Runtime.executionContextCreated", let context = data["context"] as? [String: Any], context["name"] as? String == bridge.world, let n = context["id"] as? Int {
   bridge.contexts[key, default: []].insert(n)
  } else if method == "Runtime.executionContextDestroyed", let n = data["executionContextId"] as? Int {
   bridge.contexts[key]?.remove(n)
   if capture?.instance == instance && capture?.context == n && capture?.session == session { close() }
  } else if method == "Runtime.executionContextsCleared" {
   bridge.contexts[key] = []
   if capture?.instance == instance && capture?.session == session { close() }
  } else if method == "Target.detachedFromTarget", let gone = data["sessionId"] as? String {
   bridge.sessions = bridge.sessions.filter { $0.value != gone }; bridge.contexts.removeValue(forKey: gone)
   bridge.installed.remove(gone); bridge.scripts.removeValue(forKey: gone)
  } else if method == "Page.frameAttached" || method == "Page.frameDetached" {
   install(instance)
  }
  guard method == "Runtime.bindingCalled", data["name"] as? String == binding else { return false }
  guard let context = data["executionContextId"] as? Int, bridge.contexts[key]?.contains(context) == true,
        let raw = data["payload"] as? String, raw.utf8.count <= 240000,
        let action = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
        action["nonce"] as? String == bridge.nonce, let token = action["token"] as? String,
        token.hasPrefix(bridge.nonce + ":"), let operation = action["action"] as? String else { return true }
  Task {
   do { try await handle(operation, parameters: action, instance: instance, context: context, session: session, token: token) }
   catch {
    message = error.localizedDescription
    if let model = self.model, let value = try? JSONSerialization.data(withJSONObject: ["busy":false,"message":message]), let quotedToken = try? quoted(token) {
     _ = try? await model.evaluate("globalThis.__taigaTextTools?.update(\(quotedToken),\(String(decoding:value,as:UTF8.self)))", tab: instance.id, contextID: context, sessionID: session)
    }
   }
  }
  return true
 }
 private func select(instance: BrowserInstance, context: Int, session: String?, token: String) async throws {
  guard let model, let value = try await model.evaluate("globalThis.__taigaTextTools?.snapshot(\(try quoted(token)))", tab: instance.id, contextID: context, sessionID: session) as? [String: Any],
        let valueText = value["text"] as? String, valueText.utf16.count <= 30000 else { throw BrowserFailure(message: "Поле изменилось. Выдели текст заново.") }
  if capture?.token != token || capture?.instance != instance || capture?.context != context {
   cancelImprovement(); revision = UUID()
   capture = Capture(instance: instance, profile: model.profile, context: context, session: session, token: token, editable: value["editable"] as? Bool == true, originalText: valueText)
   text = valueText; message = ""
  }
  try validate(capture!)
 }
 private func handle(_ operation: String, parameters p: [String: Any], instance: BrowserInstance, context: Int, session: String?, token: String) async throws {
  if operation == "close" {
   if capture?.instance == instance && capture?.token == token { close() }
   return
  }
  try await select(instance: instance, context: context, session: session, token: token)
  guard let model, let capture else { return }
  var p = p
  if operation == "rewrite" || operation == "apply" || (operation == "copy" && p["draft"] as? Bool == true),
     let draft = try await model.evaluate("globalThis.__taigaTextTools?.draft(\(try quoted(token)))", tab: instance.id, contextID: context, sessionID: session) as? [String: Any] {
   p["text"] = draft["text"]; p["html"] = draft["html"]
  }
  switch operation {
  case "rewrite":
   guard let mode = TextRewriteMode(rawValue: p["mode"] as? String ?? "") else { return }
   let input = p["text"] as? String ?? text
   guard input.utf16.count <= 30000, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
   if mode == .custom && (p["instruction"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw BrowserFailure(message: "Напиши, что изменить в тексте") }
   text = input
   improve(mode: mode, instruction: p["instruction"] as? String ?? "", language: p["language"] as? String ?? "русский")
  case "apply": try await apply(p["text"] as? String, html: p["html"] as? String)
  case "copy":
   let value = p["draft"] as? Bool == true ? (p["text"] as? String ?? text) : capture.originalText
   guard value.utf16.count <= 30000 else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
  case "search":
   var parts = URLComponents(string: "https://yandex.ru/search/")!; parts.queryItems = [.init(name: "text", value: capture.originalText)]
   if let url = parts.url { model.newTab(url.absoluteString) }
  case "find":
   if model.coordinator?.findController == nil { model.coordinator?.findController = FindController(model: model) }
   model.coordinator?.findController?.query = capture.originalText; model.coordinator?.findController?.show(); model.coordinator?.findController?.search()
  case "print": TAEngineAction(instance.id, 5)
  case "hide":
   switch p["duration"] as? String {
   case "twoHours": preferences.hiddenUntil = Date().addingTimeInterval(7200)
   case "today": preferences.hiddenUntil = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400)
   case "site": if let host = URL(string: try await model.evaluate("location.href", tab: instance.id, contextID: context, sessionID: session) as? String ?? "")?.host?.lowercased() { preferences.excludedHosts.insert(host) }
   default: return
   }; preferencesChanged(); close()
  case "settings": model.showSettings()
  case "cancel": cancelImprovement(); await publish()
  case "close": if self.capture?.token == capture.token { close() }
  default: return
  }
 }
 func show(tab requested: String? = nil) async throws {
  guard let model, !model.isTransitioning, let target = model.commandTarget,
        requested == nil || requested == target.instance.id,
        let url = URL(string: target.url), ["http", "https"].contains(url.scheme ?? "") else { throw BrowserFailure(message: "Выдели текст на странице") }
  close()
  let bridge = bridge(for: target.instance)
  while bridge.installing { try await Task.sleep(for: .milliseconds(25)) }
  try await installNow(target.instance, bridge: bridge)
  var candidates: [(Int, String?, [String: Any])] = []
  for (key, contexts) in bridge.contexts {
   for context in contexts {
    if let result = try? await model.evaluate("globalThis.__taigaTextTools?.open(true)", tab: target.instance.id, contextID: context, sessionID: key.isEmpty ? nil : key) as? [String: Any] { candidates.append((context, key.isEmpty ? nil : key, result)) }
   }
  }
  let focused = candidates.filter { $0.2["focused"] as? Bool == true }
  // Never choose an unfocused child behind a focused password field.
  let possible = focused.isEmpty ? candidates.filter { $0.1 == nil } : focused
  guard possible.count == 1, let chosen = possible.first, let token = chosen.2["token"] as? String else {
   for item in candidates { if let token = item.2["token"] as? String { _ = try? await model.evaluate("globalThis.__taigaTextTools?.dismiss(\(try quoted(token)))", tab: target.instance.id, contextID: item.0, sessionID: item.1) } }
   throw BrowserFailure(message: "Выдели обычный текст. Пароли и коды не редактируются.")
  }
  for item in candidates where item.0 != chosen.0 || item.1 != chosen.1 {
   if let token = item.2["token"] as? String { _ = try? await model.evaluate("globalThis.__taigaTextTools?.dismiss(\(try quoted(token)))", tab: target.instance.id, contextID: item.0, sessionID: item.1) }
  }
  try await select(instance: target.instance, context: chosen.0, session: chosen.1, token: token)
  _ = try await model.evaluate("globalThis.__taigaTextTools?.present()", tab: target.instance.id, contextID: chosen.0, sessionID: chosen.1)
 }
 func apply(_ replacement: String? = nil, html: String? = nil) async throws {
  guard let model, let capture, capture.editable else { throw BrowserFailure(message: "Это текст страницы. Скопируй результат для вставки.") }
  let replacement = replacement ?? text
  guard replacement.utf16.count <= 30000 else { throw BrowserFailure(message: "Текст слишком длинный") }
  try validate(capture)
  guard try await model.evaluate("globalThis.__taigaTextEditor?.prepare(\(try quoted(capture.token))) === true", tab: capture.instance.id, contextID: capture.context, sessionID: capture.session) as? Bool == true else { throw BrowserFailure(message: "Поле изменилось после открытия редактора. Выдели текст заново.") }
  try validate(capture)
  TAEngineFocus(capture.instance.id)
  if let html, !html.isEmpty, html.utf16.count <= 200000,
     html.replacingOccurrences(of: "</?(?:b|strong|i|em|u|s|ul|ol|li|p|br|div)\\s*/?>", with: "", options: .regularExpression).contains("<") == false {
   let board = NSPasteboard.general, previous = board.pasteboardItems?.map { item -> NSPasteboardItem in let copy = NSPasteboardItem(); for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }; return copy } ?? []
   board.clearContents(); board.setString(html, forType: .html); board.setString(replacement, forType: .string)
   let ownedChange = board.changeCount
   TAEngineAction(capture.instance.id, 10)
   defer { if board.changeCount == ownedChange { board.clearContents(); if !previous.isEmpty { board.writeObjects(previous) } } }
   try await Task.sleep(for: .milliseconds(250))
  } else { _ = try await model.devtools(capture.instance.id, "Input.insertText", ["text": replacement], sessionID: capture.session) }
  close()
 }
 func improve(mode: TextRewriteMode = .style, instruction: String = "", language: String = "русский") {
  guard !improving, let model, let capture, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
  let original = text, operation = revision
  improving = true; message = "Подготавливаю временный чат…"
  rewriteTask = Task {
   defer { if revision == operation { improving = false; rewriteTask = nil; Task { await publish() } } }
   do {
    try validate(capture)
    let result = try await ChatGPTRewrite(model: model).run(original, mode: mode, instruction: instruction, language: language) { [weak self] status in
     if self?.revision == operation { self?.message = status; Task { await self?.publish() } }
    }
    guard !Task.isCancelled, revision == operation else { return }
    try validate(capture)
    text = result; message = capture.editable ? "Проверь результат и нажми «Заменить»" : "Готово. Результат можно скопировать."
   } catch is CancellationError { }
   catch { if revision == operation { message = error.localizedDescription } }
  }
 }
 private func publish() async {
  guard let model, let capture, (try? validate(capture)) != nil else { return }
  let value: [String: Any] = ["text": text, "busy": improving, "message": message]
  guard let data = try? JSONSerialization.data(withJSONObject: value), let token = try? quoted(capture.token) else { return }
  _ = try? await model.evaluate("globalThis.__taigaTextTools?.update(\(token),\(String(decoding: data, as: UTF8.self)))", tab: capture.instance.id, contextID: capture.context, sessionID: capture.session)
 }
 func cancelImprovement() { revision = UUID(); rewriteTask?.cancel(); rewriteTask = nil; improving = false; message = "Запрос отменён" }
 func close() {
  cancelImprovement()
  if let capture, let model {
   let value = capture
   Task { _ = try? await model.evaluate("globalThis.__taigaTextTools?.dismiss(\((try? quoted(value.token)) ?? "null"))", tab: value.instance.id, contextID: value.context, sessionID: value.session) }
  }
  capture = nil
 }
 func preferencesChanged() {
  model?.write(preferences, "text-tools.json")
  guard let model else { return }
  for (instance, bridge) in bridges where model.liveInstances.contains(instance) {
   let value = config(bridge)
   Task {
    while bridge.installing { try? await Task.sleep(for: .milliseconds(25)) }
    for (session, identifier) in bridge.scripts {
     _ = try? await model.devtools(instance.id, "Page.removeScriptToEvaluateOnNewDocument", ["identifier":identifier], sessionID: session.isEmpty ? nil : session)
    }
    bridge.installed = []; bridge.scripts = [:]
    if let data = try? JSONSerialization.data(withJSONObject: value) {
     for (session, contexts) in bridge.contexts { for context in contexts {
      _ = try? await model.evaluate("globalThis.__taigaTextTools?.configure(\(String(decoding:data,as:UTF8.self)))", tab: instance.id, contextID: context, sessionID: session.isEmpty ? nil : session)
     } }
    }
    try? await installNow(instance, bridge: bridge)
   }
  }
 }
 func command(_ p: [String: Any]) async throws -> Any {
  switch p["operation"] as? String ?? "status" {
  case "capture": try await show(tab: p["tab"] as? String)
  case "apply": try await apply(p["text"] as? String)
  case "close": close()
  case "improve": improve(mode: TextRewriteMode(rawValue: p["mode"] as? String ?? "style") ?? .style, instruction: p["instruction"] as? String ?? "", language: p["language"] as? String ?? "русский")
  case "cancel": cancelImprovement()
  case "status": break
  default: throw BrowserFailure(message: "Неизвестная команда работы с текстом")
  }
  return state
 }
}

extension WindowCoordinator {
 @objc func textEditorAction() {
  guard canRunBrowserCommands else { return }
  Task { do { try await textEditor.show() } catch { model.status = error.localizedDescription } }
 }
 func installTextTools(_ instance: BrowserInstance) { textEditor.install(instance) }
 func resumeTextTools(_ instance: BrowserInstance) { textEditor.resumeDeferred(instance) }
 func receiveTextToolsEvent(_ event: [String: Any]) -> Bool { textEditor.receive(event) }
}
