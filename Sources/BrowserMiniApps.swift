import AppKit

extension BrowserModel {
 var miniAppFile: URL { directory.appendingPathComponent("miniapps-\(profile).json") }
 var activeMiniApp: MiniApp? { miniApps.websiteApps.first { $0.id == activeMiniAppID } }
 var visibleMiniAppID: String? { miniApps.showRail || miniAppOnRight ? activeMiniAppID : nil }
 var chatPanelInstance: BrowserInstance { .init(id: "panel-\(profile)", generation: panelGeneration) }
 func miniAppPage(for instanceID: String) -> BrowserTab? {
  miniAppPages.first { $0.key != "__writer" && $0.value.id == instanceID }?.value
 }
 func pageForControl(_ id: String) -> BrowserTab? {
  tabs.first { $0.id == id } ?? miniAppPage(for: id)
 }
 var miniAppRailVisible: Bool { miniApps.showRail || railNoticeID != nil }
 func toggleMiniAppRail() {
  guard !isTransitioning, !closing else { return }
  if railNoticeID != nil { clearRailNotice(); coordinator?.layout(); return }
  var next = miniApps
  next.showRail.toggle()
  do { try saveMiniApps(next) } catch { status = error.localizedDescription }
 }
 private func clearRailNotice() {
  railNoticeTimeout?.cancel()
  railNoticeTimeout = nil
  if railNoticeID != nil, library?.anchor == .rail { dismissLibrary() }
  railNoticeID = nil
 }
 private func updateMiniAppIcon(_ data: Data, app: MiniApp, page: BrowserTab) {
  // Only live favicon updates count. Never compare a new document with the disk cache.
  let baseline = miniAppBaseIcons[page.instance]
  if baseline != nil, page.faviconData == data { return }
  saveMiniAppIcon(data, id: app.id)
  guard let baseline, !page.loading else {
   miniAppBaseIcons[page.instance] = data
   return
  }
  guard data != baseline, !miniApps.showRail, visibleMiniAppID != app.id,
        !isTransitioning, !closing, !AppConfiguration.isPrivate else { return }
  let wasVisible = railNoticeID != nil
  railNoticeID = app.id
  railNoticeTimeout?.cancel()
  railNoticeTimeout = Task { [weak self] in
   do { try await Task.sleep(for: .seconds(30)) } catch { return }
   guard !Task.isCancelled, let self else { return }
   self.clearRailNotice()
   self.coordinator?.layout()
  }
  if !wasVisible { coordinator?.layout() }
 }
 func loadMiniApps() {
  clearRailNotice()
  miniAppBaseIcons.removeAll()
  if AppConfiguration.isPrivate { miniApps.showRail = false; return }
  compactPageURLs = [:]; compactPagePreparing = []
  miniAppIcons = [:]; miniAppIconRevision = UUID()
  do { miniApps = try MiniAppStore.load(miniAppFile); miniAppStoreError = nil }
  catch { miniApps = .defaults; miniAppStoreError = error.localizedDescription; status = "Не удалось прочитать мини-приложения: \(error.localizedDescription)" }
 }
 func saveMiniApps(_ next: MiniAppLibrary) throws {
  try next.validate()
  if miniAppStoreError != nil, FileManager.default.fileExists(atPath: miniAppFile.path) {
   let backup = miniAppFile.appendingPathExtension("damaged-" + UUID().uuidString)
   try FileManager.default.copyItem(at: miniAppFile, to: backup)
  }
  if !AppConfiguration.isPrivate { try MiniAppStore.save(next, to: miniAppFile) }
  let visibilityChanged = miniApps.showRail != next.showRail
  if visibilityChanged { clearRailNotice(); dismissLibrary() }
  miniApps = next; miniAppStoreError = nil
  if visibilityChanged, !miniAppOnRight, let id = activeMiniAppID, let page = miniAppPages[id] {
   if next.showRail { wakeMiniAppPage(page) }
   else { page.lastUsed = .now }
  }
  coordinator?.layout()
  synchronizeSessionStorage()
 }
 private func setMiniAppBackground(_ id: String, enabled: Bool) {
  guard !AppConfiguration.isPrivate, miniAppStoreError == nil, MiniApp.isBackgroundService(id),
        let index = miniApps.apps.firstIndex(where: { $0.id == id }), miniApps.apps[index].startsInBackground != enabled else { return }
  var next = miniApps
  next.apps[index].startsInBackground = enabled
  do { try saveMiniApps(next) } catch { status = error.localizedDescription }
 }
 private func ensureMiniAppPage(_ app: MiniApp) -> BrowserTab {
  let page: BrowserTab
  if let existing = miniAppPages[app.id] { page = existing }
  else {
   page = BrowserTab(.init(id: "miniapp-\(profile)-\(app.id)", url: app.url, title: app.title, pinned: false))
   miniAppPages[app.id] = page
  }
  if extensionsReady && !page.live {
   page.error = nil; page.live = true
   createCompactPage(page.instance, url: page.url)
  }
  return page
 }
 private func wakeMiniAppPage(_ page: BrowserTab) {
  page.lastUsed = .now
  if page.retainedDiscarded { TAEngineWakeDiscarded(page.id, page.url, nextDevToolsRequest()) }
  else { resumeMemoryPage(page) }
 }
 func openMiniApp(_ id: String, onRight: Bool = false) throws {
  dismissLibrary()
  guard !isTransitioning, !closing else { throw MiniAppError(message: "Дождись смены профиля.") }
  guard nativeSheet == nil, coordinator?.hasAttachedSheet != true else { throw MiniAppError(message: "Закрой диалоговое окно перед открытием мини-приложения.") }
  guard let app = miniApps.websiteApps.first(where: { $0.id == id }) else { throw MiniAppError(message: "Мини-приложение удалено.") }
  if let page = miniAppPages[id], closeCoordinator.intents[page.instance] != nil {
   throw MiniAppError(message: "Дождись закрытия мини-приложения.")
  }
  guard !chatCapturing, chatVoiceStatus != .starting, chatVoiceStatus != .requested else { throw MiniAppError(message: "Сначала заверши голосовой разговор ChatGPT.") }
  if panelLive {
   let panel = chatPanelInstance
   guard closeCoordinator.intents[panel] == nil else { throw MiniAppError(message: "Дождись закрытия панели ChatGPT.") }
   if chatVoiceStatus == .timedOut {
    if closeCoordinator.request(panel, purpose: .switchMiniApp(id, onRight: onRight)) { TAEngineClose(panel.id) }
    return
   }
  }
  cancelVoiceAttempt(); chatOpen = false; miniAppOnRight = onRight; activeMiniAppID = id
  let page = ensureMiniAppPage(app)
  if !onRight, railNoticeID != nil {
   var next = miniApps
   next.showRail = true
   try saveMiniApps(next)
  } else { wakeMiniAppPage(page) }
  setMiniAppBackground(id, enabled: true)
  focusedAuxiliary = page.instance; chatVoiceAfterBootstrap = false
  coordinator?.layout()
 }
 func toggleMiniApp(_ id: String) {
  if visibleMiniAppID == id && !miniAppOnRight { hideMiniApp(id) }
  else { do { try openMiniApp(id) } catch { status = error.localizedDescription } }
 }
 private func hideMiniApp(_ id: String) {
  guard activeMiniAppID == id else { return }
  activeMiniAppID = nil; focusedAuxiliary = nil; coordinator?.layout()
 }
 func closeMiniApp(_ id: String) {
  guard !isTransitioning, let page = miniAppPages[id] else { return }
  if page.live {
   if closeCoordinator.request(page.instance, purpose: .tab) { TAEngineClose(page.id) }
  } else {
   if activeMiniAppID == id { activeMiniAppID = nil }
   setMiniAppBackground(id, enabled: false)
   coordinator?.layout()
  }
 }
 func removeMiniApp(_ id: String) throws {
  guard !isTransitioning, miniApps.apps.contains(where: { $0.id == id }) else { throw MiniAppError(message: "Мини-приложение недоступно.") }
  if miniAppPages[id]?.live == true {
   guard nativeSheet == nil, coordinator?.hasAttachedSheet != true else { throw MiniAppError(message: "Закрой окно настроек перед выгрузкой сайта.") }
   pendingMiniAppRemoval.insert(id); closeMiniApp(id)
  }
  else { try finishRemovingMiniApp(id) }
 }
 func finishRemovingMiniApp(_ id: String) throws {
  try saveMiniApps(miniApps.removing(id))
  if let page = miniAppPages.removeValue(forKey: id) { miniAppBaseIcons[page.instance] = nil }
  if railNoticeID == id { clearRailNotice() }
  pendingMiniAppRemoval.remove(id)
  if activeMiniAppID == id { activeMiniAppID = nil }; coordinator?.layout()
 }
 func miniAppClosed(_ instance: BrowserInstance, cancelled: Bool, unloaded: Bool = false) -> Bool {
  guard let item = miniAppPages.first(where: { $0.value.instance == instance }) else { return false }
  if cancelled { pendingMiniAppRemoval.remove(item.key); activeMiniAppID = item.key; chatOpen = false }
  else {
   if item.key == "__writer" { miniAppPages.removeValue(forKey: item.key) }
   miniAppBaseIcons[instance] = nil
   if railNoticeID == item.key { clearRailNotice() }
   item.value.controlWake?.cancel()
   item.value.live = false; item.value.frozen = false; item.value.retainedDiscarded = false
   item.value.capturing = false; item.value.restorePosition = nil; item.value.generation = UUID().uuidString
   item.value.audioContexts.removeAll(); item.value.memoryFrameContexts = MemoryFrameContexts()
   if activeMiniAppID == item.key { activeMiniAppID = nil }
   if pendingMiniAppRemoval.contains(item.key) { do { try finishRemovingMiniApp(item.key) } catch { status = error.localizedDescription } }
   else if unloaded { setMiniAppBackground(item.key, enabled: false) }
  }
  coordinator?.layout(); return true
 }
 func receiveMiniAppEvent(_ event: [String: Any]) -> Bool {
  let type = event["event"] as? String ?? "", id = event["tab"] as? String ?? ""
  if id == "panel-\(profile)", event["generation"] as? String == panelGeneration {
   let instance = BrowserInstance(id: id, generation: panelGeneration)
   if type == "created" { prepareCompactPage(instance) }
   if type == "url", event["value"] as? String == "about:blank", compactPageURLs[instance] != nil { return true }
   if type == "capture" { chatCapturing = event["active"] as? Bool ?? false; chatVoiceStatus = chatCapturing ? .active : .idle }
   if type == "navigation", event["phase"] as? String == "request", chatBlockedHost != nil {
    chatBlockedHost = nil; DispatchQueue.main.async { [weak self] in self?.coordinator?.layout() }
   }
   if type == "url", chatBlockedHost == nil, let url = event["value"] as? String { chatPageURL = url }
   if type == "loading", event["loading"] as? Bool == false { installMiniAppKeyboard(instance); coordinator?.installTextTools(instance) }
   if (type == "focus" || type == "activation") && chatOpen { focusedAuxiliary = .init(id: id, generation: panelGeneration) }
   return false
  }
  guard let page = miniAppPages.values.first(where: { $0.id == id && $0.generation == event["generation"] as? String }) else { return false }
  if ["devtools", "devtools_event", "closed", "close_cancelled", "download", "download_started", "command"].contains(type) { return false }
  switch type {
  case "created": prepareCompactPage(page.instance); coordinator?.layout()
  case "navigation":
   switch event["phase"] as? String {
   case "document":
    miniAppBaseIcons[page.instance] = nil
    page.retainedDiscarded = false
   case "request":
    page.documentRevision = UUID()
    resumeMemoryPage(page)
    if let url = event["url"] as? String, page.restorePosition?.url != url { page.restorePosition = nil }
    if page.blockedHost != nil { page.blockedHost = nil; DispatchQueue.main.async { [weak self] in self?.coordinator?.layout() } }
   case "committed":
    page.documentRevision = UUID(); page.completedPageLoad = UUID(); restoreScroll(page)
   default: break
   }
  case "focus", "activation": if let id = visibleMiniAppID, miniAppPages[id] === page { focusedAuxiliary = page.instance }
  case "url":
   guard page.blockedHost == nil else { return true }
   if event["value"] as? String == "about:blank", compactPageURLs[page.instance] != nil { return true }
   if let url = event["value"] as? String {
    if URL(string: page.url)?.host != URL(string: url)?.host {
     page.favicon = nil; page.faviconData = nil
     miniAppBaseIcons[page.instance] = nil
    }
    page.url = url
   }
  case "title": page.title = event["value"] as? String ?? page.title
  case "loading":
   page.loading = event["loading"] as? Bool ?? false; page.back = event["back"] as? Bool ?? false; page.forward = event["forward"] as? Bool ?? false
   if !page.loading { installMiniAppKeyboard(page.instance); coordinator?.installTextTools(page.instance) }
  case "capture": page.capturing = event["active"] as? Bool ?? true
  case "favicon":
   if page.live, !page.retainedDiscarded, page.blockedHost == nil, closeCoordinator.intents[page.instance] == nil,
      event["pageURL"] as? String == page.url, let encoded = event["data"] as? String, encoded.utf8.count <= 90_000,
      let data = Data(base64Encoded: encoded), data.count <= 65_536, let icon = NSImage(data: data) {
    if let app = miniApps.apps.first(where: { miniAppPages[$0.id] === page }),
       let host = URL(string: page.url)?.host, host == URL(string: app.url)?.host {
     updateMiniAppIcon(data, app: app, page: page)
    }
    page.faviconData = data; page.favicon = icon
   }
  case "error": page.error = event["value"] as? String; status = page.error ?? ""
  default: break
  }
  return true
 }
 func openChat(voice: Bool = false, miniApp: Bool = false) {
  dismissLibrary()
  guard !isTransitioning, closeCoordinator.intents[chatPanelInstance] == nil,
        nativeSheet == nil, coordinator?.hasAttachedSheet != true else { return }
  activeMiniAppID = nil; chatOpen = true
  chatInMiniApp = voice || miniApp
  if !extensionsReady { chatVoiceAfterBootstrap = voice; chatVoiceBootstrapDeadline = ProcessInfo.processInfo.systemUptime + 10 }
  if extensionsReady && !panelLive { panelLive = true; createCompactPage(.init(id: "panel-\(profile)", generation: panelGeneration), url: AppConfiguration.chatGPTURL) }
  coordinator?.layout()
  focusedAuxiliary = .init(id: "panel-\(profile)", generation: panelGeneration)
  if voice { startChatVoice() }
 }
 func closeChatPane() {
  let needsClosure = chatCapturing || chatVoiceStatus == .starting || chatVoiceStatus == .requested || chatVoiceStatus == .timedOut
  chatVoiceAfterBootstrap = false; focusedAuxiliary = nil
  if chatVoiceStatus != .timedOut { cancelVoiceAttempt() }
  if needsClosure && panelLive {
   let instance = chatPanelInstance
   if closeCoordinator.request(instance, purpose: .tab) { TAEngineClose(instance.id) }
  } else { chatOpen = false; coordinator?.layout() }
 }
 func resumeAuxiliaryAfterBootstrap() {
  guard extensionsReady, !isTransitioning, !closing else { return }
  if let id = activeMiniAppID { do { try openMiniApp(id, onRight: miniAppOnRight) } catch { status = error.localizedDescription } }
  else if chatOpen && !panelLive {
   let voice = chatVoiceAfterBootstrap && ProcessInfo.processInfo.systemUptime <= chatVoiceBootstrapDeadline
   let compact = chatInMiniApp; chatVoiceAfterBootstrap = false; openChat(voice: voice, miniApp: compact)
  }
  for app in miniApps.apps where app.startsInBackground { _ = ensureMiniAppPage(app) }
 }
 var leftMiniAppID: String? {
  if chatOpen && chatInMiniApp { return AssistantPreset.chatgpt.id }
  return miniAppOnRight ? nil : visibleMiniAppID
 }
 var rightMiniAppID: String? {
  if chatOpen && !chatInMiniApp { return AssistantPreset.chatgpt.id }
  return miniAppOnRight ? visibleMiniAppID : nil
 }
 func openAssistant(onRight: Bool) throws {
  let id = miniApps.assistantID
  if id == AssistantPreset.chatgpt.id { openChat(miniApp: !onRight) }
  else { try openMiniApp(id, onRight: onRight) }
 }
 func toggleAssistant() {
  let id = miniApps.assistantID
  if rightMiniAppID == id {
   if id == AssistantPreset.chatgpt.id { closeChatPane() }
   else { hideMiniApp(id) }
  } else {
   do { try openAssistant(onRight: true) } catch { status = error.localizedDescription }
  }
 }
 func resizeMiniApp(_ id: String, width: Double, commit: Bool = true) throws {
  guard width.isFinite else { throw MiniAppError(message: "Некорректная ширина панели.") }
  var next = miniApps; let value = MiniApp.panelWidth(width)
  if AssistantPreset.allCases.contains(where: { $0.id == id }) { next.chatWidth = value }
  else if let index = next.apps.firstIndex(where: { $0.id == id }) { next.apps[index].width = value }
  else { throw MiniAppError(message: "Мини-приложение удалено.") }
  if commit { try saveMiniApps(next) } else { miniApps = next; coordinator?.layout() }
 }
 var commandTarget: (instance: BrowserInstance, url: String)? {
  if let focusedAuxiliary {
   if chatOpen && panelLive && focusedAuxiliary == BrowserInstance(id: "panel-\(profile)", generation: panelGeneration) { return (focusedAuxiliary, chatPageURL) }
   if let id = visibleMiniAppID, let page = miniAppPages[id], page.live, page.instance == focusedAuxiliary { return (page.instance, page.url) }
  }
  if let tab = current, tab.live, !tab.isNewTab { return (tab.instance, tab.url) }; return nil
 }
 func commandAction(_ code: Int) { if let target = commandTarget { TAEngineAction(target.instance.id, Int32(code)) } }
 @discardableResult func closeFocusedAuxiliary() -> Bool {
  guard !isTransitioning, let target = commandTarget, target.instance == focusedAuxiliary else { return false }
  if target.instance.id == "panel-\(profile)" { closeChatPane() }
  else if let id = activeMiniAppID { hideMiniApp(id) }
  return true
 }
 func miniAppCommand(_ arguments: [String: Any]) throws -> [String: Any] {
  let operation = arguments["operation"] as? String ?? "status"
  guard operation == "status" || (!isTransitioning && !closing) else { throw MiniAppError(message: "Дождись смены профиля.") }
  let id = arguments["id"] as? String ?? ""
  switch operation {
  case "status": break
  case "open": if id == "chatgpt" { openChat(voice: arguments["voice"] as? Bool ?? false, miniApp: true) } else { try openMiniApp(id) }
  case "open_assistant":
   let side = arguments["side"] as? String ?? "left"
   guard arguments["side"] == nil || arguments["side"] is String, ["left", "right"].contains(side) else {
    throw MiniAppError(message: "Выбери левую или правую панель.")
   }
   try openAssistant(onRight: side == "right")
  case "hide": if id == "chatgpt" { closeChatPane() } else { hideMiniApp(id) }
  case "close": if id == "chatgpt" { closeChatPane() } else { closeMiniApp(id) }
  case "add": guard let title = arguments["title"] as? String, let url = arguments["url"] as? String else { throw MiniAppError(message: "Нужны название и адрес сайта.") }; try saveMiniApps(miniApps.adding(title: title, url: url))
  case "add_assistant":
   guard let title = arguments["title"] as? String, let url = arguments["url"] as? String else { throw MiniAppError(message: "Нужны название и адрес нейросети.") }
   try saveMiniApps(miniApps.addingAssistant(title: title, url: url))
  case "remove": try removeMiniApp(id)
  case "move": guard let offset = arguments["offset"] as? Int, [-1, 1].contains(offset) else { throw MiniAppError(message: "Сдвиг: -1 или 1.") }; try saveMiniApps(miniApps.moving(id, by: offset))
  case "resize": guard let width = arguments["width"] as? Double else { throw MiniAppError(message: "Укажи ширину панели.") }; try resizeMiniApp(id, width: width)
  case "settings":
   var next = miniApps
   for field in ["showRail", "preferVoice"] where arguments[field] != nil {
    guard let value = arguments[field] as? Bool else { throw MiniAppError(message: "Настройка должна быть true или false.") }
    if field == "showRail" { next.showRail = value } else { next.preferVoice = value }
   }
   if let selection = arguments["assistantID"] {
    guard let id = selection as? String else { throw MiniAppError(message: "Выбери нейросеть из списка.") }
    next = try next.selectingAssistant(id)
   }
   try saveMiniApps(next)
   if arguments["showRail"] as? Bool == false, railNoticeID != nil { clearRailNotice(); coordinator?.layout() }
  default: throw MiniAppError(message: "Неизвестная операция мини-приложений.")
  }
  let assistant = miniApps.assistant
  let isChatGPT = assistant.id == AssistantPreset.chatgpt.id
  let page = miniAppPages[assistant.id]
  let assistantState: [String: Any] = [
   "id": assistant.id, "title": assistant.title, "url": assistant.url,
   "tab": isChatGPT ? chatPanelInstance.id : page?.id ?? "miniapp-\(profile)-\(assistant.id)",
   "open": leftMiniAppID == assistant.id || rightMiniAppID == assistant.id,
   "live": isChatGPT ? panelLive : page?.live == true,
   "capturing": isChatGPT ? chatCapturing : page?.capturing == true,
   "voice": isChatGPT ? chatVoiceStatus.rawValue : ChatVoiceState.idle.rawValue,
   "inMiniApp": isChatGPT ? chatInMiniApp : leftMiniAppID == assistant.id,
   "width": MiniApp.panelWidth(assistant.width), "discarded": page?.retainedDiscarded == true,
  ]
  return ["profile": profile, "showRail": miniApps.showRail, "railVisible": miniAppRailVisible, "railNoticeID": railNoticeID ?? "",
          "preferVoice": miniApps.preferVoice,
          "chatWidth": MiniApp.panelWidth(miniApps.chatWidth), "active": activeMiniAppID ?? "", "assistant": assistantState,
          "assistantPresets": miniApps.assistantPresets.map { ["id": $0.id, "title": $0.title, "url": $0.url] },
          "apps": miniApps.apps.map { app in ["id": app.id, "title": app.title, "url": app.url, "width": MiniApp.panelWidth(app.width), "hasFavicon": miniAppIcons[app.id] != nil || miniAppPages[app.id]?.favicon != nil, "tab": miniAppPages[app.id]?.id ?? "miniapp-\(profile)-\(app.id)", "live": miniAppPages[app.id]?.live == true, "visible": visibleMiniAppID == app.id, "capturing": miniAppPages[app.id]?.capturing == true, "frozen": miniAppPages[app.id]?.frozen == true, "discarded": miniAppPages[app.id]?.retainedDiscarded == true, "startsInBackground": app.startsInBackground] as [String: Any] }]
 }
}
