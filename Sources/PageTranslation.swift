import Foundation

struct BrowserFrameDocument {
 let frameID: String
 let sessionID: String?
 let parentID: String?
 let url: URL
 let loaderID: String?

 static func tree(_ tree: [String: Any], sessionID: String?) -> [Self] {
  var documents: [Self] = []
  func visit(_ tree: [String: Any]) {
   if let frame = tree["frame"] as? [String: Any], let id = frame["id"] as? String,
      let address = frame["url"] as? String, let url = URL(string: address) {
    documents.append(.init(frameID: id, sessionID: sessionID, parentID: frame["parentId"] as? String,
                           url: url, loaderID: frame["loaderId"] as? String))
   }
   for child in tree["childFrames"] as? [[String: Any]] ?? [] { visit(child) }
  }
  visit(tree)
  return documents
 }
}

extension BrowserTab {
 var pageTranslationHost: String? {
  guard let address = URL(string: url), ["https", "http"].contains(address.scheme ?? ""),
        let host = address.host(percentEncoded: true)?.lowercased(), !host.isEmpty, host != "." else { return nil }
  return host.hasSuffix(".") ? String(host.dropLast()) : host
 }
}

extension BrowserModel {
 private var pageTranslationRulesKey: String { "TAIGA.pageTranslationExcludedSites.\(profile)" }

 func restorePageTranslationRules() {
  cancelTranslationRulesImport()
  pageTranslationExcludedSites = AppConfiguration.isPrivate ? []
    : Set(AppConfiguration.defaults.stringArray(forKey: pageTranslationRulesKey) ?? [])
 }

 private func isPageTranslationExcluded(_ tab: BrowserTab) -> Bool {
  tab.pageTranslationHost.map(pageTranslationExcludedSites.contains) ?? false
 }

 func canAutoTranslatePage(_ tab: BrowserTab) -> Bool {
  guard preferences.autoTranslate, let host = tab.pageTranslationHost else { return false }
  return !pageTranslationExcludedSites.contains(host)
 }

 private func shouldMaintainPageTranslation(_ tab: BrowserTab) -> Bool {
  tab.translationManuallyRequested || (!isPageTranslationExcluded(tab)
    && (preferences.autoTranslate || tab.translated || tab.translationNeedsResume))
 }

 func setPageTranslationExcluded(_ excluded: Bool, for site: String) async {
  var rules = pageTranslationExcludedSites
  if excluded { rules.insert(site) } else { rules.remove(site) }
  await applyPageTranslationRules(rules)
 }

 func applyPageTranslationRules(_ rules: Set<String>) async {
  guard !closing, !isTransitioning, rules != pageTranslationExcludedSites else { return }
  let added = rules.subtracting(pageTranslationExcludedSites)
  pageTranslationExcludedSites = rules
  if !AppConfiguration.isPrivate {
   AppConfiguration.defaults.set(rules.sorted(), forKey: pageTranslationRulesKey)
  }
  if let tab = current, let site = tab.pageTranslationHost, added.contains(site),
     !tab.translationManuallyRequested, !tab.translationSuppressed,
     tab.translated || translationIntent?.instance == tab.instance || tab.translationNeedsResume
      || !tab.translationMissingLanguages.isEmpty || tab.translationSystemState == .waitingForRetry {
   await showOriginal(tab: tab, suppressAutomatic: false)
  }
 }

 func resetTranslationDocument(_ tab: BrowserTab, restoringMemoryURL: String? = nil) {
  let memoryWake = restoringMemoryURL.map { $0 == tab.translationMemoryURL && $0 == tab.url } ?? false
  let keepOriginal = memoryWake && tab.translationSuppressed
  let resumeManualTranslation = memoryWake && !keepOriginal && tab.translationManuallyRequested
  let resumeTranslation = resumeManualTranslation || (memoryWake && !keepOriginal && tab.translated && !isPageTranslationExcluded(tab))
  tab.translationMemoryURL = nil
  tab.translationRestoreID = nil
  if !memoryWake { tab.translationSourceOverride = nil }
  tab.memoryFrameContexts = MemoryFrameContexts()
  cancelTranslation(tab: tab.id); tab.translated = false; tab.translationFrames.removeAll()
  tab.translationPackProgress = nil
  tab.translationMessage = keepOriginal ? "Показан оригинал" : ""; tab.translationMissingLanguages.removeAll(); tab.translationKeptOriginal = false
  tab.documentRevision = UUID(); tab.translationFrameRevision += 1; tab.translationNeedsScan = true
  tab.navigationRevision = UUID()
  tab.translationAutoChecked = keepOriginal; tab.translationSuppressed = keepOriginal
  tab.translationManuallyRequested = resumeManualTranslation; tab.translationNeedsResume = resumeTranslation
  tab.translationWorkerFailed = false
  tab.translationSystemState = .ready
 }
 func trackTranslationFrameEvent(_ tab: BrowserTab, method: String, params: [String: Any], sessionID: String?) {
  if method == "Target.attachedToTarget", let child = params["sessionId"] as? String,
   let info = params["targetInfo"] as? [String: Any], info["type"] as? String == "iframe" {
   if tab.translationFrameSessions.insert(child).inserted { tab.translationFrameRevision += 1; tab.translationNeedsScan = true }
  } else if method == "Target.detachedFromTarget", let child = params["sessionId"] as? String {
   tab.translationFrameSessions.remove(child); tab.translationAttachmentConfigured.remove(child)
   tab.translationFrames = tab.translationFrames.filter { $0.value.sessionID != child }
   if translationJob?.context.sessionID == child { cancelTranslation(tab: tab.id) }
   tab.translationFrameRevision += 1; tab.translationNeedsScan = true
  } else if method == "Page.frameNavigated" || method == "Page.frameAttached" || method == "Page.frameDetached" {
   let frameID = (params["frame"] as? [String: Any])?["id"] as? String ?? params["frameId"] as? String
   if let frameID, tab.translationFrames[frameID]?.sessionID == sessionID {
    tab.translationFrames.removeValue(forKey: frameID)
    if translationJob?.context.frameID == frameID && translationJob?.context.sessionID == sessionID { cancelTranslation(tab: tab.id) }
   }
   tab.translationFrameRevision += 1; tab.translationNeedsScan = true
  }
 }
 func cancelTranslation(tab: String? = nil, resumeOnSelection: Bool = false) {
  if let tab, translationIntent?.instance.id != tab { return }
  if let instance = translationIntent?.instance, let pending = tabs.first(where: { $0.instance == instance }) {
   pending.translationPackProgress = nil
   pending.translationNeedsResume = resumeOnSelection
   if !pending.translated { pending.translationAutoChecked = false }
  }
  translationWorkerTask?.cancel(); translationWorkerTask = nil
  translationIntent = nil; translationJob = nil; translating = false
 }
 private func translationIsCurrent(_ intent: TranslationIntent, tab: BrowserTab) -> Bool {
  intent.matches(translationIntent, instance: tab.instance, profile: profile, url: tab.url) && selected == tab.id && tab.live && !isTransitioning
 }
 private func finishTranslation(_ intent: TranslationIntent) {
  guard translationIntent?.id == intent.id else { return }
  tabs.first(where: { $0.instance == intent.instance })?.translationPackProgress = nil
  translationIntent = nil; translationJob = nil; translating = false
 }
 private func requestSystemTranslation(_ request: TranslationRequest, intent: TranslationIntent) async throws -> TranslationReply {
  guard let tab = current, translationIsCurrent(intent, tab: tab) else { throw CancellationError() }
  do { return try await TranslationWorker().run(request) }
  catch is CancellationError { throw CancellationError() }
  catch {
   try Task.checkCancellation()
   guard translationIsCurrent(intent, tab: tab) else { throw CancellationError() }
   if tab.translationSystemState == .ready { tab.translationSystemState = .unavailable }
   return .failed
  }
 }
 private func translateLocally(_ request: TranslationRequest, intent: TranslationIntent,
                               route: PageTranslationRoute = .apple) async throws -> TranslationReply {
  guard translationIntent?.id == intent.id else { throw CancellationError() }
  let directory = self.directory
  let progress: @MainActor (TranslationPackProgress?) -> Void = { [weak self] progress in
   guard let self, let tab = self.current, self.translationIsCurrent(intent, tab: tab),
         tab.translationPackProgress != progress else { return }
   tab.translationPackProgress = progress
  }
  let task = Task {
   if route != .apple, case .translate(let language, let items) = request {
    let english = language == "en" ? items :
     try await OfflineTranslation.shared.translate(from: language, to: "en", items: items, directory: directory, progress: progress)
    try Task.checkCancellation()
    guard !english.isEmpty else { return TranslationReply.translated([:]) }
    if route == .offlineThenApple {
     let reply = try await requestSystemTranslation(.translate(source: "en", items: english), intent: intent)
     if case .translated = reply { return reply }
    }
    let russian = try await OfflineTranslation.shared.translate(from: "en", to: "ru", items: english, directory: directory, progress: progress)
    return .translated(Dictionary(uniqueKeysWithValues: russian.map { ($0.id, $0.text) }))
   }
   return try await requestSystemTranslation(request, intent: intent)
  }
  translationWorkerTask = task
  defer { if translationIntent?.id == intent.id { translationWorkerTask = nil } }
  return try await task.value
 }
 private func recordTranslationFailure(_ error: Error, tab: BrowserTab) {
  guard !(error is CancellationError), !Task.isCancelled else { return }
  if (error as? TranslationWorkerError) == .unavailable {
   tab.translationWorkerFailed = true
   tab.translationMessage = error.localizedDescription
  } else {
   tab.translationMessage = "Перевод: \(error.localizedDescription)"
  }
 }
 func translationEvaluate(_ expression: String, tab: String, context: Int, sessionID: String? = nil) async throws -> Any {
  let result = try await devtools(tab, "Runtime.evaluate", ["expression": expression, "contextId": context, "returnByValue": true, "awaitPromise": true], sessionID: sessionID)
  if result["exceptionDetails"] != nil { throw BrowserFailure(message: "Страница изменилась во время перевода") }
  return (result["result"] as? [String: Any])?["value"] ?? NSNull()
 }
 @discardableResult func showOriginal(tab: BrowserTab, suppressAutomatic: Bool = true) async -> Bool {
  cancelTranslation(tab: tab.id)
  let restoreID = UUID(), revision = tab.documentRevision
  tab.translationRestoreID = restoreID
  defer { if tab.translationRestoreID == restoreID { tab.translationRestoreID = nil } }
  tab.translationSuppressed = suppressAutomatic; tab.translationAutoChecked = suppressAutomatic
  tab.translationManuallyRequested = false; tab.translationMissingLanguages.removeAll(); tab.translationNeedsResume = false
  tab.translationWorkerFailed = false; tab.translationKeptOriginal = false
  tab.translationSystemState = .ready
  for context in Array(tab.translationFrames.values) {
   _ = try? await translationEvaluate("globalThis.__taigaPageTranslation?.restore()", tab: tab.id, context: context.contextID, sessionID: context.sessionID)
   guard tab.documentRevision == revision, tab.translationRestoreID == restoreID else { return false }
  }
  tab.translated = false
  tab.translationMessage = "Показан оригинал"
  return true
 }
 func translateWithSource(_ source: String?, tab: BrowserTab) async {
  guard current === tab, tab.live, !tab.loading, !isTransitioning, !closing,
        ["http", "https"].contains(URL(string: tab.url)?.scheme ?? "") else { return }
  let revision = tab.documentRevision, selection = selectionRequest
  guard await showOriginal(tab: tab), current === tab,
        tab.documentRevision == revision, selectionRequest == selection, !isTransitioning, !closing else { return }
  tab.translationSourceOverride = source
  await prepareTranslation(tab: tab)
 }
 func frameDocuments(_ tab: BrowserTab, includeNonWebDocuments: Bool = false, timeout: TimeInterval = 30,
                     validate: () throws -> Void) async throws -> (mainFrameID: String?, documents: [BrowserFrameDocument]) {
  var documents: [String: BrowserFrameDocument] = [:], mainFrameID: String?
  func collect(_ tree: [String: Any], sessionID: String?) {
   for document in BrowserFrameDocument.tree(tree, sessionID: sessionID) {
    guard includeNonWebDocuments || ["http", "https"].contains(document.url.scheme ?? "") ||
          ["about:blank", "about:srcdoc"].contains(document.url.absoluteString) else { continue }
    if documents[document.frameID] == nil || sessionID != nil { documents[document.frameID] = document }
    if sessionID == nil && mainFrameID == nil { mainFrameID = document.frameID }
   }
  }
  func configure(_ sessionID: String?) async throws {
   let key = sessionID ?? ""
   if !tab.translationAttachmentConfigured.contains(key) {
    _ = try await devtools(tab.id, "Target.setAutoAttach", ["autoAttach": true, "waitForDebuggerOnStart": false, "flatten": true, "filter": [["type": "iframe", "exclude": false], ["exclude": true]]], sessionID: sessionID, timeout: timeout)
    try validate(); tab.translationAttachmentConfigured.insert(key)
    _ = try await devtools(tab.id, "Page.enable", sessionID: sessionID, timeout: timeout)
   }
  }
  try await configure(nil)
  let root = try await devtools(tab.id, "Page.getFrameTree", timeout: timeout)
  try validate()
  guard let tree = root["frameTree"] as? [String: Any] else { throw BrowserFailure(message: "Страница ещё не готова") }
  collect(tree, sessionID: nil)
  var visited: Set<String> = [], deferred: Set<String> = []
  while let child = tab.translationFrameSessions.subtracting(visited).sorted().first {
   visited.insert(child)
   do {
    let result = try await devtools(tab.id, "Page.getFrameTree", sessionID: child, timeout: timeout)
    try validate()
    guard let tree = result["frameTree"] as? [String: Any], let frame = tree["frame"] as? [String: Any],
     let parent = frame["parentId"] as? String, documents[parent] != nil else {
     // A caller may also attach an unrelated iframe through the MCP client.
     deferred.insert(child); continue
    }
    try await configure(child); try validate()
    collect(tree, sessionID: child)
    // A nested child may have arrived before its parent session was visited.
    visited.subtract(deferred); deferred.removeAll()
   } catch {
    try validate(); tab.translationFrameSessions.remove(child); tab.translationAttachmentConfigured.remove(child)
   }
  }
  return (mainFrameID, documents.values.sorted { $0.frameID < $1.frameID })
 }
 private func translationContexts(_ tab: BrowserTab, intent: TranslationIntent) async throws -> [TranslationFrameContext] {
  let documentRevision = tab.documentRevision, frameRevision = tab.translationFrameRevision
  func validate() throws {
   guard translationIsCurrent(intent, tab: tab), tab.documentRevision == documentRevision else { throw CancellationError() }
  }
  let (mainFrameID, documents) = try await frameDocuments(tab, validate: validate)
  let frameIDs = Set(documents.map(\.frameID))
  tab.translationFrames = tab.translationFrames.filter { frameIDs.contains($0.key) }
  guard let scriptURL = Bundle.main.url(forResource: "translation", withExtension: "js") else { throw BrowserFailure(message: "Не найден модуль перевода") }
  let script = try String(contentsOf: scriptURL, encoding: .utf8)
  var contexts: [TranslationFrameContext] = []
  let ordered = documents.filter { $0.frameID == mainFrameID } + documents.filter { $0.frameID != mainFrameID }
  for document in ordered {
   do {
    let world = try await devtools(tab.id, "Page.createIsolatedWorld", ["frameId": document.frameID, "worldName": "TAIGA Translation"], sessionID: document.sessionID)
    try validate()
    guard let id = world["executionContextId"] as? Int else { continue }
    let context = TranslationFrameContext(frameID: document.frameID, contextID: id, sessionID: document.sessionID,
                                          isMainFrame: document.frameID == mainFrameID)
    if tab.translationFrames[context.frameID] != context {
     _ = try await translationEvaluate(script, tab: tab.id, context: id, sessionID: context.sessionID)
     try validate(); tab.translationFrames[context.frameID] = context
    }
    contexts.append(context)
   } catch { try validate(); tab.translationFrames.removeValue(forKey: document.frameID) }
  }
  if frameRevision == tab.translationFrameRevision { tab.translationNeedsScan = false }
  return contexts
 }
 func toggleTranslation() async {
  guard let tab = current, !tab.isNewTab else { return }
  if (tab.translated && !tab.translationWorkerFailed) || translating { await showOriginal(tab: tab) }
  else { await prepareTranslation(tab: tab) }
 }
 func retryPageTranslationIfLanguageInstalled() async {
  guard let tab = current, !tab.translationMissingLanguages.isEmpty else { return }
  func canRetry() -> Bool {
   translationTimer != nil && tab.live && !isTransitioning && !translating && !tab.translationWorkerFailed && !tab.translationSuppressed
    && tab.translationSystemState == .ready
    && shouldMaintainPageTranslation(tab)
  }
  guard canRetry() else { return }
  let instance = tab.instance, revision = tab.documentRevision, selection = selectionRequest
  let waiting = tab.translationMissingLanguages
  guard case .availability(let statuses) = try? await TranslationWorker().run(.availability(waiting.sorted())),
        waiting.contains(where: { statuses[$0] == .installed }),
        current?.instance == instance, selectionRequest == selection,
        tab.documentRevision == revision, tab.translationMissingLanguages == waiting,
        canRetry() else { return }
  await prepareTranslation(tab: tab, incremental: tab.translated, rescan: true)
 }
 func prepareTranslation(tab: BrowserTab, incremental: Bool = false, automatic: Bool = false, rescan: Bool = false) async {
  guard tab.id == selected, tab.live, !tab.isNewTab, !isTransitioning, !translating,
   tab.translationRestoreID == nil,
   incremental || !tab.translated || tab.translationWorkerFailed || (!automatic && tab.translationSystemState == .waitingForRetry),
   !automatic || (canAutoTranslatePage(tab) && translationTimer != nil && !tab.translationAutoChecked && !tab.translationSuppressed && !tab.translationWorkerFailed),
   ["http", "https"].contains(URL(string: tab.url)?.scheme ?? "") else { return }
  let resuming = tab.translationNeedsResume
  let rescan = rescan || tab.translationWorkerFailed
  let retryingSystem = !automatic && !incremental && tab.translationSystemState != .ready
  if retryingSystem { tab.translationSystemState = .ready }
  tab.translationWorkerFailed = false
  tab.translationNeedsResume = false
  tab.translationAutoChecked = true; tab.translationSuppressed = false
  if !automatic && !incremental && !rescan { tab.translationManuallyRequested = true }
  if !incremental { tab.translationMessage = "" }
  let intent = TranslationIntent(instance: tab.instance, profile: profile, url: tab.url)
  translationIntent = intent; translating = true
  do {
   let contexts = try await translationContexts(tab, intent: intent)
   if retryingSystem || (!tab.translationMissingLanguages.isEmpty && (rescan || (!incremental && !automatic))) {
    for context in contexts {
     _ = try? await translationEvaluate("__taigaPageTranslation.retryWaiting()", tab: tab.id, context: context.contextID, sessionID: context.sessionID)
     guard translationIsCurrent(intent, tab: tab) else { throw CancellationError() }
    }
    tab.translationMissingLanguages.removeAll()
    if tab.translated { tab.translationMessage = "Переведено на русский" }
   }
   for context in contexts {
    // A scan clears the dirty flag before translation results are applied.
    if incremental, !rescan, !resuming, let state = try? await translationEvaluate("__taigaPageTranslation.status()", tab: tab.id, context: context.contextID, sessionID: context.sessionID) as? [String: Any], state["dirty"] as? Bool == false { continue }
    guard let scan = try await translationEvaluate("__taigaPageTranslation.scan()", tab: tab.id, context: context.contextID, sessionID: context.sessionID) as? [String: Any], let token = scan["token"] as? String, let raw = scan["nodes"] as? [[String: String]] else { throw BrowserFailure(message: "Не удалось прочитать текст страницы") }
    let nodes = raw.compactMap { value -> TranslationText? in
     guard let id = value["id"], let text = value["text"] else { return nil }
     return .init(id: id, text: text, language: value["language"])
    }
    guard translationIsCurrent(intent, tab: tab) else { throw CancellationError() }
    if nodes.isEmpty { continue }
    let documentLanguage = scan["language"] as? String
    let sourceOverride = context.isMainFrame ? tab.translationSourceOverride : nil
    let detected = await Task.detached(priority: .userInitiated) {
     PageTranslationLanguages.resolve(nodes, documentLanguage: documentLanguage, sourceOverride: sourceOverride)
    }.value
    guard translationIsCurrent(intent, tab: tab) else { throw CancellationError() }
    guard tab.translationFrames[context.frameID] == context else { continue }
    if detected.allSatisfy({ $0 == nil }) && tab.translationMessage.isEmpty {
     tab.translationMessage = "Перевод: Не удалось определить язык страницы"
    }
    var groups: [String: [TranslationText]] = [:], order: [String] = [], ignored: [String] = [], waiting: [String] = []
    for (node, language) in zip(nodes, detected) {
     guard let language, language != "ru" else { ignored.append(node.id); continue }
     if groups[language] == nil { order.append(language) }
     groups[language, default: []].append(node)
    }
    var availability: [String: TranslationReply.Availability] = [:]
    if !order.isEmpty && tab.translationSystemState == .ready {
     let probe = !order.contains("en") && order.contains(where: OfflineTranslationCatalog.supports) ? order + ["en"] : order
     let reply = try await translateLocally(.availability(probe), intent: intent)
     guard translationIsCurrent(intent, tab: tab) else { throw CancellationError() }
     if case .availability(let result) = reply, probe.allSatisfy({ result[$0] != nil }) {
      availability = result
     } else { tab.translationSystemState = .unavailable }
    }
    var next: PageTranslationWork?
    for (index, language) in order.enumerated() {
     guard let group = groups[language] else { continue }
     let status = availability[language]
     let hasFallback = OfflineTranslationCatalog.supports(language)
     if tab.translationSystemState != .ready && !hasFallback {
      waiting.append(contentsOf: group.map(\.id))
      tab.translationSystemState = .waitingForRetry
      continue
     }
     if status == .unsupported && !hasFallback {
      tab.translationKeptOriginal = true
      ignored.append(contentsOf: group.map(\.id))
      tab.translationMessage = "Перевод \(language) → русский пока недоступен"
      continue
     }
     if status != .installed && !hasFallback {
      waiting.append(contentsOf: group.map(\.id))
      tab.translationMissingLanguages.insert(language)
      continue
     }
     let route: PageTranslationRoute
     if status == .installed { route = .apple }
     else if language != "en" && availability["en"] == .installed { route = .offlineThenApple }
     else { route = .offline }
     next = .init(intent: intent, context: context, token: token, source: language, route: route, nodes: group,
                  moreLanguages: index < order.count - 1)
     break
    }
    guard tab.translationFrames[context.frameID] == context else { continue }
    if !ignored.isEmpty || !waiting.isEmpty {
     try await settleTranslationNodes(tab: tab.id, context: context, token: token, ignored: ignored, waiting: waiting)
    }
    guard translationIsCurrent(intent, tab: tab) else { throw CancellationError() }
    if !waiting.isEmpty { showWaitingTranslationMessage(tab) }
    guard let next else { continue }
    translationJob = next
    Task { await performTranslation(next) }
    return
   }
   finishTranslation(intent)
  } catch {
   if translationIntent?.id == intent.id {
    recordTranslationFailure(error, tab: tab)
    finishTranslation(intent)
   }
  }
 }
 private func performTranslation(_ job: PageTranslationWork) async {
  guard let tab = tabs.first(where: { $0.instance == job.intent.instance }),
        translationIsCurrent(job.intent, tab: tab) else { return }
  defer { finishTranslation(job.intent) }
  var route = job.route
  do {
   let items = job.nodes.map { TranslationRequest.Item(id: $0.id, text: $0.text) }
   if route != .apple && !tab.translated { tab.translationMessage = "Подготавливаю локальный перевод…" }
   var reply = try await translateLocally(.translate(source: job.source, items: items), intent: job.intent, route: route)
   if route == .apple && OfflineTranslationCatalog.supports(job.source) {
    switch reply {
    case .missingModel, .failed:
     try Task.checkCancellation()
     guard translationIsCurrent(job.intent, tab: tab), tab.translationFrames[job.context.frameID] == job.context else { throw CancellationError() }
     route = .offline
     tab.translationMessage = "Подготавливаю локальный перевод…"
     reply = try await translateLocally(.translate(source: job.source, items: items), intent: job.intent, route: route)
    default: break
    }
   }
   guard case .translated(var translated) = reply else {
    if case .missingModel = reply { throw TranslationWorkerError.missingModel }
    throw TranslationWorkerError.unavailable
   }
   try Task.checkCancellation()
   guard translationIsCurrent(job.intent, tab: tab), tab.translationFrames[job.context.frameID] == job.context else { throw CancellationError() }
   if route != .apple {
    let skipped = items.filter { item in
     !OfflineTranslationText.preservesValues(item.text, translated[item.id] ?? "")
    }.map(\.id)
    if !skipped.isEmpty {
     skipped.forEach { translated.removeValue(forKey: $0) }
     try await settleTranslationNodes(tab: tab.id, context: job.context, token: job.token, ignored: skipped, waiting: [])
     guard translationIsCurrent(job.intent, tab: tab), tab.translationFrames[job.context.frameID] == job.context else {
      throw CancellationError()
     }
     tab.translationKeptOriginal = true
    }
   }
   let values = String(decoding: try JSONSerialization.data(withJSONObject: translated), as: UTF8.self)
   let result = try await translationEvaluate("__taigaPageTranslation.apply(\(try jsonString(job.token)),\(values),\(job.moreLanguages))", tab: tab.id, context: job.context.contextID, sessionID: job.context.sessionID) as? [String: Int]
   guard translationIsCurrent(job.intent, tab: tab) else { return }
   if let count = result?["applied"], count > 0 {
    tab.translated = true
    if !tab.translationMissingLanguages.isEmpty || tab.translationSystemState == .waitingForRetry { showWaitingTranslationMessage(tab) }
    else if tab.translationKeptOriginal { tab.translationMessage = "Часть страницы переведена. Некоторые фрагменты остались в оригинале." }
    else { tab.translationMessage = "Переведено на русский" }
   } else if route != .apple && tab.translationKeptOriginal {
    tab.translationMessage = tab.translated
     ? "Часть страницы переведена. Некоторые фрагменты остались в оригинале."
     : "Не удалось перевести фрагменты с сохранением исходного текста."
   }
  } catch TranslationWorkerError.missingModel {
   if translationIsCurrent(job.intent, tab: tab), tab.translationFrames[job.context.frameID] == job.context {
    tab.translationMissingLanguages.insert(job.source)
    showWaitingTranslationMessage(tab)
    try? await settleTranslationNodes(tab: tab.id, context: job.context, token: job.token, ignored: [],
                                     waiting: job.nodes.map(\.id), moreLanguages: job.moreLanguages)
   }
  } catch {
   if translationIsCurrent(job.intent, tab: tab), !(error is CancellationError) {
    if route == .apple, tab.translationSystemState != .ready, tab.translationFrames[job.context.frameID] == job.context {
     tab.translationSystemState = .waitingForRetry
     showWaitingTranslationMessage(tab)
     try? await settleTranslationNodes(tab: tab.id, context: job.context, token: job.token, ignored: [],
                                      waiting: job.nodes.map(\.id), moreLanguages: job.moreLanguages)
    } else if route != .apple {
     tab.translationWorkerFailed = true
     tab.translationMessage = error is URLError ? "Не удалось скачать языковой пакет. Попробуй ещё раз." : error.localizedDescription
    } else { recordTranslationFailure(error, tab: tab) }
   }
  }
 }
 private func showWaitingTranslationMessage(_ tab: BrowserTab) {
  if tab.translationSystemState == .waitingForRetry {
   tab.translationMessage = tab.translated
    ? "Часть страницы переведена. Системный переводчик сейчас недоступен."
    : "Системный переводчик сейчас недоступен. Попробуй перевести страницу ещё раз."
  } else {
   tab.translationMessage = tab.translated
    ? "Часть страницы переведена. Для остального нужны языковые пакеты."
    : "Для перевода этой страницы нужен языковой пакет."
  }
 }
 private func settleTranslationNodes(tab: String, context: TranslationFrameContext, token: String,
                                     ignored: [String], waiting: [String], moreLanguages: Bool = false) async throws {
  let encoder = JSONEncoder()
  let ignoredIDs = String(decoding: try encoder.encode(ignored), as: UTF8.self)
  let waitingIDs = String(decoding: try encoder.encode(waiting), as: UTF8.self)
  _ = try await translationEvaluate("__taigaPageTranslation.settle(\(try jsonString(token)),\(ignoredIDs),\(waitingIDs),\(moreLanguages))",
                                    tab: tab, context: context.contextID, sessionID: context.sessionID)
 }
 func setPageTranslationExposed(_ exposed: Bool) {
  guard exposed, !closing else {
   translationTimer?.invalidate()
   translationTimer = nil
   return
  }
  guard translationTimer == nil else { return }
  let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
   Task { @MainActor in await self?.refreshDynamicTranslation() }
  }
  timer.tolerance = 0.2
  translationTimer = timer
  Task { [weak self] in
   await self?.retryPageTranslationIfLanguageInstalled()
   await self?.refreshDynamicTranslation()
  }
 }
 func refreshDynamicTranslation() async {
  guard translationTimer != nil, !translationRefreshInFlight, !translating, !isTransitioning,
        let tab = current, tab.live, !tab.loading else { return }
  guard !tab.translationSuppressed, !tab.translationWorkerFailed,
        shouldMaintainPageTranslation(tab) else { return }
  translationRefreshInFlight = true
  defer { translationRefreshInFlight = false }
  let revision = tab.documentRevision
  if tab.translationNeedsResume { await prepareTranslation(tab: tab, incremental: true); return }
  if !tab.translated && !tab.translationAutoChecked { await prepareTranslation(tab: tab, automatic: true); return }
  if tab.translationNeedsScan { await prepareTranslation(tab: tab, incremental: true); return }
  for context in Array(tab.translationFrames.values) {
   let state = try? await translationEvaluate("globalThis.__taigaPageTranslation?.status()", tab: tab.id, context: context.contextID, sessionID: context.sessionID) as? [String: Any]
   guard translationTimer != nil, !isTransitioning, !tab.translationSuppressed, shouldMaintainPageTranslation(tab),
         current === tab, tab.documentRevision == revision else { return }
   guard let state else {
    tab.translationNeedsScan = true; await prepareTranslation(tab: tab, incremental: true); return
   }
   if state["dirty"] as? Bool == true { await prepareTranslation(tab: tab, incremental: true); return }
  }
 }
 private func jsonString(_ value: String) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
}
