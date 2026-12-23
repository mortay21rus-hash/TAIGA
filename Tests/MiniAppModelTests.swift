import AppKit
import ImageIO
@main struct MiniAppModelTests {
 @MainActor static func main() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-mini-model-" + UUID().uuidString), suite = "taiga.mini." + UUID().uuidString
  setenv("TAIGA_DATA_DIR", root.path, 1); setenv("TAIGA_DEFAULTS_SUITE", suite, 1)
  defer { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
  func check(_ value: @autoclosure () -> Bool, _ text: String) { precondition(value(), text); print("PASS \(text)") }
  let model = BrowserModel(); let original = model.persistedSession
  TestEngine.reset()
  check(model.miniAppPages.isEmpty, "launch does not create background mini-app renderers")
  try model.openMiniApp("telegram")
  let page = model.miniAppPages["telegram"]!
  check(TestEngine.creates.count == 1 && page.live, "first mini-app click lazily creates exactly one browser")
  check(TestEngine.createURLs == [""] && TestEngine.navigations.isEmpty, "no placeholder navigation enters history before mobile mode is ready")
  var mobileCalls: [(String, [String: Any])] = []
  TestEngine.protocolCall = { id, request, method, json in
   mobileCalls.append((method, (try! JSONSerialization.jsonObject(with: Data(json.utf8))) as! [String: Any]))
   model.receive(["event": "devtools", "tab": id, "generation": page.generation, "id": request, "success": true, "payload": "{}"])
  }
  model.receive(["event": "created", "tab": page.id, "generation": page.generation])
  for _ in 0..<100 where TestEngine.navigations.isEmpty { await Task.yield() }
  check(TestEngine.navigations.last?.url == page.url && mobileCalls.map(\.0) == ["Emulation.setUserAgentOverride", "Emulation.setDeviceMetricsOverride", "Emulation.setTouchEmulationEnabled"], "mobile identity and viewport rules precede website navigation")
  check(mobileCalls[1].1["width"] as? Int == 0 && mobileCalls[1].1["height"] as? Int == 0, "mobile mode follows live native dimensions instead of freezing a phone width")
  TestEngine.protocolCall = nil

  check(model.persistedSession == original, "mini-apps never enter the ordinary tab/session list")
  try model.openMiniApp("telegram"); try model.openMiniApp("max")
  check(TestEngine.creates.count == 2 && model.miniAppPages["telegram"]?.id != model.miniAppPages["max"]?.id, "reopening retains each app page and switching creates only the selected site")
  check(model.liveInstances.contains(page.instance), "auxiliary page participates in profile and quit closure")
  model.closeMiniApp("telegram")
  check(TestEngine.closes.last == page.id, "unloading asks Chromium to close normally")
  model.browserCloseCancelled(page.instance, url: page.url, applicationQuit: false)
  check(page.live && model.activeMiniAppID == "telegram", "canceling beforeunload retains the draft and shows its panel")
  try model.removeMiniApp("telegram")
  check(model.miniApps.apps.contains { $0.id == "telegram" }, "removing a live mini-app waits for close confirmation")
  model.browserCloseCancelled(page.instance, url: page.url, applicationQuit: false)
  check(model.miniApps.apps.contains { $0.id == "telegram" }, "canceling removal preserves the shortcut too")
  try model.removeMiniApp("telegram"); model.browserClosed(page.instance)
  check(!model.miniApps.apps.contains { $0.id == "telegram" }, "confirmed removal deletes only its own shortcut")
  let saved = try MiniAppStore.load(root.appendingPathComponent("miniapps-\(model.profile).json"))
  check(saved == model.miniApps, "confirmed catalog edits are persisted")
  check(model.persistedSession == original, "auxiliary closure leaves the ordinary session unchanged")
  let focusModel = BrowserModel(); try focusModel.openMiniApp("max")
  let focusedPage = focusModel.miniAppPages["max"]!; let mainSession = focusModel.persistedSession
  focusModel.receive(["event": "focus", "tab": focusedPage.id, "generation": focusedPage.generation])
  TestEngine.reset(); _ = focusModel.handleShortcut(key: 87, modifiers: .command)
  check(TestEngine.closes.isEmpty && focusedPage.live && focusModel.activeMiniAppID == nil && focusModel.persistedSession == mainSession,
        "Cmd-W hides the mini-app and preserves its background connection and the ordinary tab")
  let mail = model.miniAppPages["max"]!
  mail.url = "https://example.test/attachment.zip"
  model.receive(["event": "download_started", "tab": mail.id, "generation": mail.generation, "sourceURL": mail.url, "committedURL": "https://example.test/mail"])
  check(mail.restorationURL == "https://example.test/mail", "mini-app attachment downloads retain the previous document for restoration")
  model.receive(["event": "download", "tab": mail.id, "generation": mail.generation, "profile": model.profile, "id": 900, "complete": true, "percent": 100])
  check(mail.url == "https://example.test/mail", "completed mini-app downloads do not become repeated attachment navigations")
  let pendingVoice = BrowserModel(); pendingVoice.panelLive = true; pendingVoice.chatOpen = true; pendingVoice.chatVoiceStatus = .requested
  TestEngine.reset(); pendingVoice.closeChatPane()
  check(TestEngine.closes == ["panel-\(pendingVoice.profile)"] && pendingVoice.chatOpen, "closing a pending microphone request closes its browser instead of hiding it")
  let waitingVoice = BrowserModel(); waitingVoice.panelLive = true; waitingVoice.chatOpen = true; waitingVoice.chatVoiceStatus = .requested
  var blocked = false; do { try waitingVoice.openMiniApp("max") } catch { blocked = true }
  check(blocked && waitingVoice.chatOpen, "switching mini-apps cannot silently hide a pending voice permission request")
  let stalled = BrowserModel(); stalled.panelLive = true; stalled.chatOpen = true; stalled.chatVoiceStatus = .timedOut
  let stalledPanel = stalled.chatPanelInstance
  TestEngine.reset()
  try stalled.openMiniApp("max")
  check(TestEngine.closes == [stalledPanel.id] && stalled.chatOpen && stalled.activeMiniAppID == nil,
        "switching after a voice timeout waits for the old panel to close")
  stalled.browserCloseCancelled(stalledPanel, url: nil, applicationQuit: false)
  check(stalled.chatOpen && stalled.chatVoiceStatus == .timedOut && stalled.activeMiniAppID == nil,
        "cancelling the panel close leaves the timed-out request visible")
  try stalled.openMiniApp("max")
  stalled.browserClosed(.init(id: stalledPanel.id, generation: UUID().uuidString))
  check(stalled.activeMiniAppID == nil, "an unrelated close callback cannot release the queued switch")
  stalled.browserClosed(stalledPanel)
  check(!stalled.panelLive && !stalled.chatOpen && stalled.activeMiniAppID == "max",
        "confirmed panel closure opens the selected mini-app")
  let boot = BrowserModel(); boot.extensionsReady = false; TestEngine.reset(); try boot.openMiniApp("max")
  check(TestEngine.creates.isEmpty, "clicking a site during bootstrap waits for its profile extensions")
  boot.extensionsReady = true; boot.resumeAuxiliaryAfterBootstrap()
  check(TestEngine.creates.count == 1 && boot.miniAppPages["max"]?.live == true, "a queued startup panel opens after extension bootstrap completes")
  let bootVoice = BrowserModel(); bootVoice.extensionsReady = false; bootVoice.openChat(voice: true)
  check(bootVoice.chatVoiceAfterBootstrap && !bootVoice.panelLive, "explicit voice intent can wait briefly for startup without creating a premature renderer")
  bootVoice.closeChatPane()
  check(!bootVoice.chatVoiceAfterBootstrap && !bootVoice.chatOpen, "closing a queued voice panel revokes delayed microphone activation")
  let resized = BrowserModel(); try resized.resizeMiniApp("max", width: 520); try resized.resizeMiniApp("chatgpt", width: 640)
  let widths = try MiniAppStore.load(root.appendingPathComponent("miniapps-\(resized.profile).json"))
  check(widths.apps.first(where: { $0.id == "max" })?.width == 520 && widths.chatWidth == 640, "site and assistant widths persist independently")
  let links = MiniAppFavicon.links(Data(#"<link rel="icon" href="/brand.png"><link rel="icon" href="file:///tmp/no"><link rel="icon" href="https://other.test/leak.png">"#.utf8), page: URL(string: "https://example.test/mobile")!)
  check(links.map(\.absoluteString) == ["https://example.test/brand.png"], "favicon discovery stays on the configured website and rejects local or third-party URLs")
  let logo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/MiniApps/ChatGPT.png")
  let icon = MiniAppFavicon.png(try Data(contentsOf: logo))!
  let source = CGImageSourceCreateWithData(icon as CFData, nil)!, metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
  check((metadata[kCGImagePropertyPixelWidth] as! NSNumber).intValue <= 64 && icon.count <= 65_536, "site icons are decoded to a bounded native PNG before caching")
  check(MiniAppFavicon.png(Data(repeating: 0, count: 262_145)) == nil, "oversized icon responses are rejected before decoding")
  let chat = BrowserModel(); chat.openChat(miniApp: true); mobileCalls = []; TestEngine.navigations = []
  TestEngine.protocolCall = { id, request, method, json in
   mobileCalls.append((method, (try! JSONSerialization.jsonObject(with: Data(json.utf8))) as! [String: Any]))
   chat.receive(["event": "devtools", "tab": id, "generation": chat.panelGeneration, "id": request, "success": true, "payload": "{}"])
  }
  chat.receive(["event": "created", "tab": "panel-\(chat.profile)", "generation": chat.panelGeneration])
  for _ in 0..<100 where TestEngine.navigations.isEmpty { await Task.yield() }
  check(TestEngine.navigations.last?.url == AppConfiguration.chatGPTURL && !mobileCalls.contains { $0.0 == "Emulation.setUserAgentOverride" }, "compact ChatGPT starts a temporary chat and retains desktop web identity for voice")
  TestEngine.protocolCall = nil
  try resized.resizeMiniApp("chatgpt", width: 280)
  check(resized.miniApps.chatWidth >= 332, "panel minimum leaves a 320px mobile viewport beside its native divider")

  let rail = BrowserModel()
  try rail.openMiniApp("max")
  let mini = rail.miniAppPages["max"]!
  let sidebar = rail.preferences.sidebar
  let badge = MiniAppFavicon.png(try Data(contentsOf: logo.deletingLastPathComponent().appendingPathComponent("Alice.png")))!
  func favicon(_ bytes: Data, url: String? = nil, generation: String? = nil) {
   rail.receive(["event": "favicon", "tab": mini.id, "generation": generation ?? mini.generation,
                 "pageURL": url ?? mini.url, "data": bytes.base64EncodedString()])
  }
  rail.toggleMiniAppRail()
  let hidden = try MiniAppStore.load(rail.miniAppFile)
  check(!hidden.showRail && !rail.miniAppRailVisible && rail.preferences.sidebar == sidebar && mini.live,
        "toolbar hides only the mini-app rail and keeps its live service")
  favicon(icon); favicon(icon)
  favicon(badge, url: "https://other.test"); favicon(badge, generation: "stale")
  check(!rail.miniAppRailVisible, "initial, repeated and stale favicons do not reveal the rail")
  favicon(badge)
  let timer = rail.railNoticeTimeout
  check(rail.miniAppRailVisible && rail.railNoticeID == "max" && timer != nil && rail.visibleMiniAppID == nil,
        "a new favicon reveals only the rail without reopening a hidden conversation")
  let persisted = try MiniAppStore.load(rail.miniAppFile)
  check(persisted == hidden, "a notification never changes profile preferences")
  rail.showLibrary(.history, from: .rail)
  check(rail.library?.anchor == .rail, "the transient rail keeps its own library anchors")
  favicon(badge); favicon(icon)
  check(rail.railNoticeTimeout == timer, "duplicates and returning to the baseline do not extend the timer")
  favicon(badge)
  check(timer?.isCancelled == true && rail.railNoticeTimeout != timer, "a fresh notification restarts the full interval")
  rail.toggleMiniAppRail()
  check(!rail.miniAppRailVisible && rail.railNoticeTimeout == nil && rail.library == nil, "manual dismissal cancels a preview immediately")
  favicon(icon)
  check(!rail.miniAppRailVisible, "clearing a badge does not reopen a dismissed rail")
  rail.receive(["event": "navigation", "phase": "document", "tab": mini.id, "generation": mini.generation])
  favicon(badge)
  check(!rail.miniAppRailVisible, "a new document learns a fresh baseline")
  favicon(icon)
  rail.toggleMiniApp("max")
  check(rail.miniApps.showRail && rail.visibleMiniAppID == "max" && rail.railNoticeTimeout == nil,
        "opening the notifying app explicitly keeps it open")
  favicon(badge); favicon(icon)
  check(rail.railNoticeTimeout == nil, "an already visible rail never auto-hides")
  rail.toggleMiniAppRail()
  favicon(badge); favicon(icon)
  let closingTimer = rail.railNoticeTimeout
  rail.closeMiniApp("max"); rail.browserClosed(mini.instance)
  check(closingTimer?.isCancelled == true && rail.miniAppBaseIcons.isEmpty && !rail.miniAppRailVisible,
        "unloading discards the notice, pending timeout and old icon baseline")
  rail.toggleMiniAppRail()
  check(rail.miniApps.showRail && rail.preferences.sidebar == sidebar, "restoring the rail never changes tab position")

 }
}
