import AppKit
import Observation
import NaturalLanguage

@Observable final class BrowserTab: Identifiable {
 let id: String
 var generation = UUID().uuidString
 var instance: BrowserInstance { .init(id: id, generation: generation) }
 var url: String; var title: String; var pinned: Bool
 var groupID: String?
 var muted = false
 var live = false; var loading = false; var back = false; var forward = false
 var error: String?; var lastUsed = Date(); var translated = false
 var blockedHost: String?
 var faviconData: Data?
 var favicon: NSImage?
 var restorationURL: String?
 var openerID: String?
 var transient = false
 var standalone = false
 var frozen = false; var retainedDiscarded = false; var capturing = false
 var audioContexts: [String: String] = [:]
 @ObservationIgnored var memoryFrameContexts = MemoryFrameContexts()
 @ObservationIgnored var lastPressureInspection = Date.distantPast
 @ObservationIgnored var idleMemoryRecheck: IdleMemoryRecheck?
 var translationMessage = ""
 var translationPackProgress: TranslationPackProgress?
 var translationKeptOriginal = false
 var translationMissingLanguages: Set<String> = []
 var translationSourceOverride: String?
 @ObservationIgnored var translationRestoreID: UUID?
 var translationAutoChecked = false; var translationSuppressed = false
 var translationManuallyRequested = false
 var translationWorkerFailed = false
 var translationSystemState: PageTranslationSystemState = .ready
 var translationNeedsResume = false
 var translationMemoryURL: String?
 var translationFrames: [String: TranslationFrameContext] = [:]
 var translationFrameSessions: Set<String> = []
 var translationAttachmentConfigured: Set<String> = []
 var translationFrameRevision = 0
 var documentRevision = UUID() {
  didSet { lastPressureInspection = .distantPast }
 }
 var navigationRevision = UUID()
 var translationNeedsScan = true
 var restorePosition: ScrollPosition?
 @ObservationIgnored var completedPageLoad = UUID()
 @ObservationIgnored var controlWake: Task<Void, Error>?
 @ObservationIgnored var navigationTrail: NavigationTrail?
 @ObservationIgnored var hasRestoredNavigation = false
 @ObservationIgnored var navigationCheckpointPending = false
 init(_ saved: SavedTab) {
  let address = BrowserAddress.canonicalTabURL(saved.url)
  id = saved.id; url = address; title = address == "taiga://newtab" ? BrowserUI.string("Новая вкладка") : saved.title; pinned = saved.pinned
  groupID = saved.groupID
  muted = saved.muted ?? false
  restorePosition = saved.scroll; faviconData = saved.favicon; favicon = saved.favicon.flatMap(NSImage.init(data:))
  navigationTrail = saved.navigationTrail?.validated(for: address)
 }
 var saved: SavedTab {
  let address = restorationURL ?? url
  return .init(id: id, url: address, title: restorationURL == "taiga://newtab" ? BrowserUI.string("Новая вкладка") : title,
               pinned: pinned, scroll: restorePosition, favicon: faviconData,
               navigationTrail: navigationTrail?.matches(address) == true ? navigationTrail : nil, groupID: groupID, muted: muted ? true : nil)
 }
 var isNewTab: Bool { url == "taiga://newtab" }
 var isExtensionApproval: Bool { url == ExtensionPackageApproval.url }
 var isExtensionManager: Bool { BrowserAddress.extensionManagerDisplayURL(url) != nil }
 var displayAddress: String {
  if let blockedHost { return blockedHost }
  if isNewTab || isExtensionApproval { return "" }
  return BrowserAddress.internalDisplayURL(url) ?? url
 }
 var symbol: String {
  if blockedHost != nil { return "exclamationmark.shield" }
  let host = URL(string: url)?.host ?? ""
  if BrowserAddress.internalDisplayURL(url) != nil {
   return ["extensions": "puzzlepiece.extension", "settings": "gearshape", "history": "clock.arrow.circlepath", "downloads": "arrow.down.circle", "bookmarks": "star", "version": "info.circle", "credits": "doc.text", "inspect": "curlybraces", "flags": "switch.2", "policy": "checkmark.shield"][host] ?? "leaf"
  }
  if host.contains("youtube") { return "play.rectangle.fill" }
  if host.contains("chatgpt") { return "sparkles" }
  if host.contains("telegram") { return "paperplane.fill" }
  return isNewTab ? "leaf.fill" : "globe"
 }
}
struct Download: Codable, Identifiable {
 var id = UUID().uuidString
 var engineID: Int; var engineSession: String; var name: String; var path: String; var percent: Int
 var complete: Bool; var cancelled: Bool; var paused: Bool
 var sourceState: ImportedDownload.State?
 var sourceStartMicroseconds: Int64?
 var interrupted: Bool?
 var resumable: Bool?
 var nativeStart: String?
 var shutdownPaused: Bool?
 var receivedBytes: Int64? = nil
 var totalBytes: Int64? = nil
 var sourceHost: String? = nil
 var removedFromList: Bool? = nil
 var isActive: Bool { removedFromList != true && !complete && !cancelled && interrupted != true }
 var canResume: Bool { removedFromList != true && (isActive ? paused : interrupted == true && resumable == true) }
 var canCancel: Bool { isActive || (canResume && shutdownPaused == true) }
 var canRemoveFromList: Bool { removedFromList != true && (complete || cancelled) }
}
struct BrowserFailure: LocalizedError { let message: String; var errorDescription: String? { message } }

enum LibrarySection: String {
 case downloads, history, bookmarks
}

enum MiniAppRailSheet: Identifiable {
 case manager, add, colors
 var id: Self { self }
}

struct LibraryPopover: Equatable {
 enum Anchor: String { case rail, toolbar }
 let section: LibrarySection
 let anchor: Anchor
}

@MainActor @Observable final class BrowserModel {
 static let profiles = AppConfiguration.isPrivate ? [("agent", "Инкогнито")] : AppConfiguration.isDedicatedAgent
  ? [("agent", "Агент")]
  : [("personal", "Личный"), ("work", "Работа"), ("agent", "Агент")]
 let directory: URL
 let engine: EngineCapabilities
 @ObservationIgnored lazy var trackerProtection = ThreatProtection(directory: directory, kind: .trackers)
 @ObservationIgnored lazy var threatProtection = ThreatProtection(directory: directory)
 var startPageVisible = false
 var startPageDarkInk = false
 var startPageWallpaper: CGImage?
 var startTiles: [StartTile]?
 var startTileStoreError: String?
 @ObservationIgnored var pendingStartTileImport: StartTilePreview?
 @ObservationIgnored var startTileImportRequest = UUID()
 @ObservationIgnored var pendingSiteZoomImport: SiteZoomPreview?
 @ObservationIgnored var siteZoomImportRequest = UUID()
 var engineControlGeneration = UUID().uuidString
 var engineControlLive = false
 var engineControlID: String { "control-\(profile)" }
 var extensionsReady: Bool
 var extensionsLoading = false
 var deferredCloseOperation: CloseOperation?
 var installedExtensions: [InstalledExtensionInfo] = []
 var recentlyClosed: [SavedTab] = []
 @ObservationIgnored var importedClosedTabIDs: Set<String> = []
 var tabs: [BrowserTab] = []; var selected = ""; var profile = "personal"
 var tabGroups: [BrowserTabGroup] = []
 var activeGroup: String?
 @ObservationIgnored lazy var historySearch = BrowserHistorySearch(model: self)
 var previewTheme: BrowserTheme?
 var preferences = Preferences(); var bookmarks: [Bookmark] = []
 var bookmarkFavicons: [String: NSImage] = [:]
 var addressShortcuts: [AddressShortcut] = []
 var pageTranslationExcludedSites: Set<String> = []
 @ObservationIgnored var pendingTranslationRulesImport: TranslationRulesPreview?
 @ObservationIgnored var translationRulesImportRequest = UUID()
 var bookmarkFolders: [BookmarkFolder] = [] { didSet { rebuildBookmarkPaths() } }
 var bookmarkStoreError: String?
 @ObservationIgnored var bookmarkPaths: [String: [String]] = [:]
 @ObservationIgnored var lastSavedBookmarkLibrary: BookmarkLibrary?
 @ObservationIgnored var pendingBookmarkImport: BookmarkImportPreview?
 @ObservationIgnored var pendingHistoryImport: HistoryImportPreview?
 @ObservationIgnored var historyImportRequest = UUID()
 @ObservationIgnored var pendingDownloadImport: DownloadImportPreview?
 @ObservationIgnored var downloadImportRequest = UUID()
 @ObservationIgnored var historyImportBusy = false
 var historyImportJob: HistoryImportJob?
 var extensionPackageJob: ExtensionPackageJob?
 @ObservationIgnored var extensionPackageBusy = false
 @ObservationIgnored var extensionPackageTask: Task<Void, Never>?
 @ObservationIgnored let packageLoader: ExtensionPackageLoader
 @ObservationIgnored var pendingSessionImport: SessionImportPreview?
 @ObservationIgnored var sessionImportRevision = UUID()
 @ObservationIgnored var sessionImportRequest = UUID()
 var downloadsByProfile: [String: [Download]] = [:]
 @ObservationIgnored var downloadOrigins: [String: BrowserInstance] = [:]
 let downloadSession = UUID().uuidString
 var storedDownloads: [Download] { downloadsByProfile[profile] ?? [] }
 var downloads: [Download] { storedDownloads.filter { $0.removedFromList != true } }
 var address = ""; var chatOpen = false
 var miniApps = MiniAppLibrary.defaults
 var miniAppPages: [String: BrowserTab] = [:]
 var miniAppOnRight = false
 @ObservationIgnored var compactPageURLs: [BrowserInstance: String] = [:]
 @ObservationIgnored var compactPagePreparing: Set<BrowserInstance> = []
 var activeMiniAppID: String? {
  didSet {
   guard oldValue != activeMiniAppID else { return }
   let now = Date()
   if let oldValue { miniAppPages[oldValue]?.lastUsed = now }
   if let activeMiniAppID { miniAppPages[activeMiniAppID]?.lastUsed = now }
  }
 }
 var pendingMiniAppRemoval: Set<String> = []
 var miniAppStoreError: String?
 var chatCapturing = false
 var chatInMiniApp = false
 var miniAppIcons: [String: NSImage] = [:]
 @ObservationIgnored var miniAppIconRevision = UUID()
 @ObservationIgnored var miniAppBaseIcons: [BrowserInstance: Data] = [:]
 @ObservationIgnored var railNoticeTimeout: Task<Void, Never>?
 var railNoticeID: String?
 var miniAppRailSheet: MiniAppRailSheet?
 var focusedAuxiliary: BrowserInstance?
 var chatPageURL = AppConfiguration.chatGPTURL
 @ObservationIgnored var chatVoiceAfterBootstrap = false
 @ObservationIgnored var chatVoiceBootstrapDeadline = 0.0
 var chatVoiceStatus: ChatVoiceState = .idle
 @ObservationIgnored var chatVoiceTask: Task<Void, Never>?
 @ObservationIgnored var chatVoiceRequest = UUID()
 var status = ""; var agentActive = false; var translating = false
 var recognizingPageText = false
 var library: LibraryPopover?
 func showLibrary(_ section: LibrarySection, from anchor: LibraryPopover.Anchor? = nil) {
  guard !isTransitioning, !closing, nativeSheet == nil, coordinator?.hasAttachedSheet != true else { return }
  if settingsWindow?.isVisible == true {
   settingsWindow?.hideBrowserPanel()
   coordinator?.window.makeKeyAndOrderFront(nil)
  }
  coordinator?.endPageFullscreen()
  tabHistoryPopoverOpen = false
  mediaPopoverOpen = false
  let preferred = anchor ?? (section == .bookmarks ? .rail : .toolbar)
  library = LibraryPopover(section: section, anchor: miniAppRailVisible ? preferred : .toolbar)
 }
 func dismissLibrary() { library = nil }
 var tabHistoryPopoverOpen = false
 var mediaPopoverOpen = false
 @ObservationIgnored var mediaReferences: [String: BrowserMediaReference] = [:]
 @ObservationIgnored var siteDataReferences: [String: SiteDataReference] = [:]
 var coreSettingsBusy = false
 @ObservationIgnored var coreSettingsWorker: BrowserInstance?
 @ObservationIgnored var coreSettingsReady = false
 @ObservationIgnored var searchEngineScopes: [String: SearchEnginesScope] = [:]
 var siteSearchCatalog: SiteSearchCatalog?
 @ObservationIgnored var navigationRequests: [String: (BrowserInstance, String, String, Set<Int>)] = [:]
 var sessionStoreError: String?
 var windowWidth = 1360.0
 var closeCoordinator = CloseCoordinator()
 var finalizingQuit = false
 var isTransitioning: Bool { closeCoordinator.operation != nil || finalizingQuit || deferredCloseOperation != nil }
 var panelLive = false
 var panelGeneration = UUID().uuidString { didSet { chatBlockedHost = nil } }
 var chatBlockedHost: String?
 @ObservationIgnored var coordinator: WindowCoordinator?
 @ObservationIgnored var control: ControlServer?
 @ObservationIgnored var callbacks: [Int: (Result<[String: Any], Error>) -> Void] = [:]
 @ObservationIgnored var callbackOwners: [Int: BrowserInstance] = [:]
 @ObservationIgnored var eventSubscriptions: Set<BrowserInstance> = []
 @ObservationIgnored var protocolEvents: [String: [[String: Any]]] = [:]
 @ObservationIgnored var navigationEvents: [[String: Any]] = []
 @ObservationIgnored var request = 10
 @ObservationIgnored var saveTask: DispatchWorkItem?
 @ObservationIgnored var sleepTimer: Timer?
 @ObservationIgnored var memoryPressureSource: DispatchSourceMemoryPressure?
 @ObservationIgnored var memoryPressureLevel: MemoryPressureLevel?
 @ObservationIgnored var memoryPressureQueue = MemoryPressureQueue()
 @ObservationIgnored var memoryPressureScheduled = false
 @ObservationIgnored lazy var updateAuthorizer = UpdateAuthorizer { path in path.withCString { TAEngineAuthorizeUpdate($0) } }
 @ObservationIgnored var isTrimmingMemory = false
 @ObservationIgnored var closing = false
 @ObservationIgnored var translationIntent: TranslationIntent?
 @ObservationIgnored var translationJob: PageTranslationWork?
 @ObservationIgnored var translationWorkerTask: Task<TranslationReply, Error>?
 @ObservationIgnored var translationTimer: Timer?
 @ObservationIgnored var translationRefreshInFlight = false
 @ObservationIgnored var elementSnapshots: [BrowserInstance: BrowserElementSnapshot] = [:]
 @ObservationIgnored var elementInputInFlight: Set<BrowserInstance> = []
 @ObservationIgnored var nativeSheet: (id: UUID, dismiss: @MainActor () -> Void)?
 @ObservationIgnored var pendingExternalURLs: [String] = []
 @ObservationIgnored var externalOpenTask: DispatchWorkItem?
 @ObservationIgnored var settingsWindow: NSWindow?
 var settingsSection = "general"
 var settingsRoute = UUID()
 @ObservationIgnored var selectionRequest = UUID()

 init(engine: EngineCapabilities = .current, packageLoader: @escaping ExtensionPackageLoader = { request, root in try await ExtensionPackageDownload(request: request, root: root).run() }) {
  self.engine = engine; extensionsReady = AppConfiguration.isPrivate || !engine.usesPersistentExtensions
  self.packageLoader = packageLoader
  directory = AppConfiguration.dataDirectory
  do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { status = error.localizedDescription }
  if let data = try? Data(contentsOf: directory.appendingPathComponent("preferences.json")), var raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
   if raw["showBookmarks"] == nil { raw["showBookmarks"] = false }
   if let encoded = try? JSONSerialization.data(withJSONObject: raw), let saved = try? JSONDecoder().decode(Preferences.self, from: encoded) { preferences = saved }
  }
  bookmarks = Self.defaultBookmarks
  let savedProfile = AppConfiguration.isPrivate ? nil : AppConfiguration.defaults.string(forKey: "TAIGA.profile")
  profile = Self.profiles.first { $0.0 == savedProfile }?.0 ?? Self.profiles[0].0
  for (id, _) in Self.profiles {
   let saved: [Download] = read("downloads-\(id).json") ?? []
   downloadsByProfile[id] = saved.map { value in
    if value.removedFromList == true { return value }
    var item = value
    if item.isActive { item.interrupted = true }
    item.paused = false
    item.resumable = nil
    if item.name.isEmpty {
     item.name = item.path.isEmpty ? "Файл" : URL(fileURLWithPath: item.path).lastPathComponent
     if item.name.isEmpty { item.name = "Файл" }
    }
    return item
   }
  }
  restore(includeSaved: preferences.restoreSession)
  loadMiniApps()
  let pending: [String] = read("pending-open.json") ?? []
  pendingExternalURLs = pending.compactMap { BrowserAddress.external($0)?.absoluteString }
 }
 var current: BrowserTab? { tabs.first { $0.id == selected } }
 var profileTitle: String { BrowserUI.string(Self.profiles.first { $0.0 == profile }?.1 ?? "Личный") }
 var chromeHeight: Double {
  let tabsHeight = preferences.sidebar ? 36 : TabStrip(width: windowWidth, count: ordered.count).visibleHeight
  return tabsHeight + 44 + (preferences.showBookmarks ? 24 : 0)
 }
 var allOrdered: [BrowserTab] { tabs.filter(\.pinned) + tabs.filter { !$0.pinned } }
 var ordered: [BrowserTab] { tabs.filter(\.pinned) + tabs.filter { !$0.pinned && $0.groupID == activeGroup } }
 func read<T: Decodable>(_ name: String) -> T? { guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }; return try? JSONDecoder().decode(T.self, from: data) }
 func write<T: Encodable>(_ value: T, _ name: String) {
  guard !AppConfiguration.isPrivate || name == "control.json" else { return }
  do { let u = directory.appendingPathComponent(name); try JSONEncoder().encode(value).write(to: u, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path) } catch { status = "Не удалось сохранить: \(error.localizedDescription)" }
 }
 var persistedSession: SavedSession {
  let savedTabs = tabs.filter { !$0.transient || $0.pinned }.map(\.saved)
  let opener = current?.openerID.flatMap { id in savedTabs.contains(where: { $0.id == id }) ? id : nil }
  let savedSelection = savedTabs.contains(where: { $0.id == selected }) ? selected : opener ?? savedTabs.first?.id
  return SavedSession(tabs: savedTabs, selected: savedSelection, groups: tabGroups.isEmpty ? nil : tabGroups, activeGroup: activeGroup)
 }
 @discardableResult func synchronizeSessionStorage(_ session: SavedSession? = nil) -> Bool {
  if AppConfiguration.isPrivate { return true }
  guard engine.features.sessionStorageRestore else { return true }
  let identifiers = (session ?? persistedSession).tabs.map(\.id) +
   miniApps.websiteApps.map { "miniapp-\(profile)-\($0.id)" } + ["panel-\(profile)"]
  guard let data = try? JSONEncoder().encode(Array(Set(identifiers)).sorted()),
        TAEngineSaveSessionStorageTabs(profile, String(decoding: data, as: UTF8.self)) else {
   status = "Не удалось сохранить данные вкладок"
   return false
  }
  return true
 }
 func saveSessionCheckpoint(restoring scroll: (tabID: String, position: ScrollPosition)? = nil) throws {
  guard !AppConfiguration.isPrivate else { return }
  if let sessionStoreError { throw BrowserFailure(message: sessionStoreError) }
  checkpointNavigation()
  var session = persistedSession
  if let scroll {
   guard let index = session.tabs.firstIndex(where: { $0.id == scroll.tabID && $0.url == scroll.position.url }) else {
    throw BrowserFailure(message: "Вкладка недоступна для восстановления")
   }
   session.tabs[index].scroll = scroll.position
  }
  do {
   try SessionImportStore(directory: directory).saveSession(session, profile: profile)
   guard synchronizeSessionStorage(session) else { throw BrowserFailure(message: status) }
  }
  catch {
   if case SessionStorageFailure.unreadable = error { sessionStoreError = error.localizedDescription }
   status = "Сессия не сохранена: \(error.localizedDescription)"
   throw error
  }
 }
 func save() {
  guard !closing, !AppConfiguration.isPrivate else { return }
  if sessionStoreError == nil { try? saveSessionCheckpoint() }
  write(preferences, "preferences.json")
  if bookmarkStoreError == nil, bookmarkLibrary != lastSavedBookmarkLibrary {
   do { try BookmarkStore(directory: directory).save(bookmarkLibrary, profile: profile); lastSavedBookmarkLibrary = bookmarkLibrary }
   catch { bookmarkStoreError = error.localizedDescription; status = "Закладки не сохранены: \(error.localizedDescription)" }
  }
 }
 func scheduleSave() { saveTask?.cancel(); let task = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }; saveTask = task; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task) }
 func restore(includeSaved: Bool = true) {
  pendingSessionImport = nil; sessionImportRevision = UUID(); sessionImportRequest = UUID(); pendingHistoryImport = nil; historyImportRequest = UUID()
  pendingDownloadImport = nil; downloadImportRequest = UUID()
  restoreBookmarks()
  restoreAddressShortcuts()
  restoreStartTiles()
  restorePageTranslationRules()
  cancelSiteZoomImport()
  let closed = (try? SessionImportStore(directory: directory).loadClosedHistory(profile: profile)) ?? .init()
  recentlyClosed = closed.tabs; importedClosedTabIDs = closed.importedIDs
  let saved: SavedSession?
  do { saved = try SessionImportStore(directory: directory).loadSession(profile: profile); sessionStoreError = nil }
  catch { saved = nil; sessionStoreError = error.localizedDescription; status = error.localizedDescription }
  tabs = includeSaved ? saved?.tabs.map(BrowserTab.init) ?? [] : []
  tabGroups = includeSaved ? saved?.groups ?? [] : []
  var knownGroups: Set<String> = []
  tabGroups = tabGroups.filter { !$0.id.isEmpty && $0.id.utf8.count <= 128 && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && knownGroups.insert($0.id).inserted }
  for tab in tabs { if let group = tab.groupID, !knownGroups.contains(group) { tab.groupID = nil } }
  activeGroup = includeSaved ? saved?.activeGroup.flatMap { knownGroups.contains($0) ? $0 : nil } : nil
  if tabs.isEmpty { tabs = [BrowserTab(.init(id: UUID().uuidString, url: "taiga://newtab", title: "Новая вкладка", pinned: false))] }
  selected = tabs.first { $0.id == saved?.selected }?.id ?? tabs[0].id
  if let selected = current, !selected.pinned { activeGroup = selected.groupID }
  address = current?.displayAddress ?? ""
 }
 func start() {
  trackerProtection.tick()
  threatProtection.tick()
  installNativeBridges(); startEngineControl(); select(selected)
  control = ControlServer(model: self)
  coordinator?.updateStartVisibility()
  sleepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
   Task { @MainActor in self?.threatProtection.tick(); self?.trackerProtection.tick(); self?.sleepIdleTabs() }
  }
  startMemoryPressureMonitoring()
  drainExternalURLs()
 }
 func openExternalURLs(_ values: [String]) {
  let urls = values.compactMap { BrowserAddress.external($0)?.absoluteString }
  guard !urls.isEmpty else { return }
  pendingExternalURLs.append(contentsOf: urls); write(pendingExternalURLs, "pending-open.json")
  drainExternalURLs()
 }
 func drainExternalURLs() {
  externalOpenTask?.cancel(); externalOpenTask = nil
  guard !pendingExternalURLs.isEmpty, !finalizingQuit, !closing else { return }
  if isTransitioning || nativeSheet != nil || coordinator?.hasAttachedSheet == true {
   let task = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.drainExternalURLs() } }
   externalOpenTask = task; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task); return
  }
  let urls = pendingExternalURLs; pendingExternalURLs.removeAll()
  for url in urls { newTab(url) }
  // Save the tabs before acknowledging the durable launch queue.
  save(); write(pendingExternalURLs, "pending-open.json"); coordinator?.showBrowser()
 }
 @discardableResult func newTab(_ url: String = "taiga://newtab", select: Bool = true) -> BrowserTab {
  if isTransitioning, let current { return current }
  let t = BrowserTab(.init(id: UUID().uuidString, url: url, title: URL(string: url)?.host ?? url, pinned: false))
  t.groupID = activeGroup
  if t.isExtensionApproval {
   t.title = ExtensionPackageApproval.title; t.transient = true; t.openerID = selected
  }
  if t.isExtensionManager { t.title = BrowserUI.string("Расширения") }
  tabs.append(t)
  if select { self.select(t.id) } else { ensureTabBrowser(t) }
  scheduleSave(); coordinator?.layout()
  if select && t.isNewTab && NSApp.isActive {
   DispatchQueue.main.async { [weak self] in
    guard let self, current?.id == t.id, !isTransitioning, !closing else { return }
    NotificationCenter.default.post(name: .taigaFocusAddress, object: self)
   }
  }
  return t
 }
 private func ensureTabBrowser(_ tab: BrowserTab) {
  guard extensionsReady, !tab.isNewTab, !tab.live else { return }
  guard synchronizeSessionStorage() else { return }
  tab.live = true
  TAEngineSetAudioMuted(tab.id, tab.muted)
  if engine.features.portableNavigation, let trail = tab.navigationTrail, trail.matches(tab.url),
     let data = try? JSONEncoder().encode(trail) {
   TAEngineCreateWithNavigation(tab.id, profile, tab.url, tab.generation, String(decoding: data, as: UTF8.self))
  } else { TAEngineCreate(tab.id, profile, tab.url, tab.generation) }
 }
 func preparePageForControl(_ id: String) async throws {
  if pageForControl(id)?.blockedHost != nil || (id == chatPanelInstance.id && chatBlockedHost != nil) {
   throw BrowserFailure(message: "Переход заблокирован защитой от опасных сайтов.")
  }
  guard let tab = pageForControl(id), !tab.isNewTab,
        tab.live || tabs.contains(where: { $0 === tab }) else { return }
  tab.lastUsed = Date()
  if tab.controlWake == nil && (!tab.live || tab.retainedDiscarded || tab.frozen) {
   let instance = tab.instance, owner = profile, url = tab.url
   let previousLoad = tab.completedPageLoad, previousError = tab.error
   tab.controlWake = Task { [weak self, weak tab] in
    guard let self, let tab else { throw BrowserFailure(message: "Вкладка закрыта") }
    defer { tab.controlWake = nil }
    @MainActor func checkOwner() throws {
     guard !Task.isCancelled, self.profile == owner, !self.isTransitioning, !self.closing,
      tab.instance == instance, self.pageForControl(id) === tab,
      self.closeCoordinator.intents[instance] == nil else {
      throw BrowserFailure(message: "Вкладка изменилась во время пробуждения")
     }
    }
    try checkOwner()
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(8)
    if tab.retainedDiscarded {
     tab.translationMemoryURL = url
     _ = try await self.devtools(id, "TAIGA.wakeDiscarded", ["url": url], timeout: 2)
    } else if tab.frozen {
     _ = try await self.devtools(id, "Page.setWebLifecycleState", ["state": "active"], timeout: 2)
     try checkOwner()
     tab.frozen = false
     return
    } else {
     guard self.extensionsReady else { throw BrowserFailure(message: "Профиль ещё загружается") }
     self.ensureTabBrowser(tab)
    }
    while clock.now < deadline {
     try checkOwner()
     if !tab.live || tab.error != previousError {
      throw BrowserFailure(message: tab.error ?? "Не удалось разбудить вкладку")
     }
     if !tab.retainedDiscarded && !tab.loading && tab.completedPageLoad != previousLoad {
      guard tab.url == url else { throw BrowserFailure(message: "Адрес вкладки изменился во время пробуждения") }
      tab.lastUsed = Date()
      return
     }
     try? await Task.sleep(for: .milliseconds(50))
    }
    throw BrowserFailure(message: "Страница не проснулась за 8 секунд")
   }
  }
  if let wake = tab.controlWake { try await wake.value }
 }
 func select(_ id: String) {
  guard !isTransitioning, !closing, let t = tabs.first(where: { $0.id == id }) else { return }
  if !t.pinned { activeGroup = t.groupID }
  focusedAuxiliary = nil
  let request = UUID(), switched = selected != id
  selectionRequest = request
  let now = Date()
  library = nil
  if switched {
   tabHistoryPopoverOpen = false
   coordinator?.stopSpeech()
   current?.lastUsed = now
   cancelTranslation(resumeOnSelection: true); coordinator?.endPageFullscreen()
  }
  selected = id; t.lastUsed = now; address = t.displayAddress
  ensureTabBrowser(t)
  let wakeURL = t.retainedDiscarded ? t.url : nil
  if let wakeURL { t.translationMemoryURL = wakeURL }
  TAEngineSelect(t.isNewTab ? "" : t.id, wakeURL, wakeURL == nil ? 0 : nextDevToolsRequest())
  if wakeURL == nil { resumeMemoryPage(t, evenIfActive: true) }
  coordinator?.layout(); scheduleSave(); coordinator?.resumeTextTools(t.instance)
  if switched && !t.translationMissingLanguages.isEmpty {
   Task {
    guard selectionRequest == request else { return }
    await retryPageTranslationIfLanguageInstalled()
   }
  }
 }
 func navigate(_ input: String, tab: BrowserTab? = nil) {
  guard let t = tab ?? current else { return }
  t.controlWake?.cancel()
  t.lastUsed = Date()
  if t.id == selected { library = nil; selectionRequest = UUID() }
  resetTranslationDocument(t)
  var searchTemplate: String?
  if let pointer = TAEngineCopySearchTemplate(profile) { searchTemplate = String(cString: pointer); free(pointer) }
  let u = BrowserAddress.resolve(input, searchEngine: preferences.searchEngine, searchTemplate: searchTemplate).absoluteString
  if URL(string: t.url)?.host != URL(string: u)?.host { t.faviconData = nil; t.favicon = nil }
  t.url = u; t.restorationURL = nil; t.restorePosition = nil; t.error = nil; t.translated = false
  if t.id == selected { address = t.displayAddress }
  if t.live { resumeMemoryPage(t); TAEngineNavigate(t.id, u) }
  else if extensionsReady { t.live = true; TAEngineCreate(t.id, profile, u, t.generation) }
  if t.id == selected { TAEngineSelect(t.id, nil, 0) }; coordinator?.layout(); scheduleSave()
 }
 func close(_ id: String) {
  guard !isTransitioning, let tab = tabs.first(where: { $0.id == id }) else { return }
  coordinator?.stopSpeech(tab: id)
  guard tab.live else { removeTab(id); return }
  if closeCoordinator.request(tab.instance, purpose: .tab) { TAEngineClose(id) }
 }
 func removeTab(_ id: String) {
  guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
  if !tabs[index].transient {
   recentlyClosed.append(tabs[index].saved)
   recentlyClosed = Array(recentlyClosed.suffix(ClosedTabHistory.capacity))
   saveRecentlyClosed()
  }
  let opener = tabs[index].openerID
  let displayedIndex = ordered.firstIndex(where: { $0.id == id }) ?? 0
  let wasSelected = selected == id; tabs.remove(at: index)
  if tabs.isEmpty { _ = newTab() }
  else if wasSelected {
   let candidates = ordered
   if candidates.isEmpty { _ = newTab() }
   else {
    let next = candidates.first(where: { $0.id == opener }) ?? candidates[min(displayedIndex, candidates.count - 1)]; selected = next.id
    if !isTransitioning { select(next.id) } else { address = next.displayAddress }
   }
  }
  coordinator?.layout(); scheduleSave()
 }
 @discardableResult func reopenClosedTab(id: String? = nil, profile expectedProfile: String? = nil) -> BrowserTab? {
  guard !isTransitioning, !closing, expectedProfile == nil || expectedProfile == profile,
        let index = id.flatMap({ value in recentlyClosed.firstIndex { $0.id == value } }) ?? (id == nil ? recentlyClosed.indices.last : nil) else { return nil }
  var saved = recentlyClosed.remove(at: index)
  saveRecentlyClosed(); saved.id = UUID().uuidString
  if let group = saved.groupID, !tabGroups.contains(where: { $0.id == group }) { saved.groupID = nil }
  let tab = BrowserTab(saved); tabs.append(tab); select(tab.id); return tab
 }
 func removeClosedTab(id: String, profile expectedProfile: String) throws {
  guard expectedProfile == profile, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Нужен текущий профиль из списка закрытых вкладок")
  }
  guard let index = recentlyClosed.firstIndex(where: { $0.id == id }) else {
   throw BrowserFailure(message: "Запись закрытой вкладки уже удалена или недоступна")
  }
  var remaining = recentlyClosed
  remaining.remove(at: index)
  try persistRecentlyClosed(remaining)
  recentlyClosed = remaining
 }
 private func saveRecentlyClosed() {
  do { try persistRecentlyClosed(recentlyClosed) }
  catch { status = "Не удалось сохранить закрытые вкладки: \(error.localizedDescription)" }
 }
 private func persistRecentlyClosed(_ tabs: [SavedTab]) throws {
  guard !AppConfiguration.isPrivate else { return }
  let history = ClosedTabHistory(tabs: tabs, importedIDs: importedClosedTabIDs)
  try SessionImportStore(directory: directory).saveClosedHistory(history, profile: profile)
 }
 private func arrangementTarget(_ id: String) throws -> BrowserTab {
  guard !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись завершения закрытия или смены профиля") }
  guard let tab = tabs.first(where: { $0.id == id }) else { throw BrowserFailure(message: "Вкладка не найдена в текущем профиле") }
  guard closeCoordinator.intents[tab.instance] == nil else { throw BrowserFailure(message: "Вкладка ожидает решения о закрытии") }
  return tab
 }
 @discardableResult func setTabPinned(_ id: String, pinned: Bool) throws -> Bool {
  let tab = try arrangementTarget(id)
  guard !tab.isExtensionApproval else { return false }
  guard tab.pinned != pinned else { return false }
  tab.pinned = pinned
  if !pinned { tab.groupID = activeGroup }
  if pinned { resumeMemoryPage(tab) }
  scheduleSave(); coordinator?.layout(); return true
 }
 @discardableResult func moveTab(_ id: String, to index: Int) throws -> Int {
  let tab = try arrangementTarget(id)
  guard tabs.indices.contains(index) else { throw BrowserFailure(message: "Позиция вкладки выходит за пределы списка") }
  let displayed = ordered
  guard let previous = displayed.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Вкладка не найдена") }
  let pinnedCount = displayed.filter(\.pinned).count
  let lower = tab.pinned ? 0 : pinnedCount
  let upper = tab.pinned ? pinnedCount - 1 : displayed.count - 1
  let destination = min(upper, max(lower, index))
  guard previous != destination else { return destination }
  let remainingGroup = displayed.filter { $0.id != id && $0.pinned == tab.pinned }
  var stored = tabs
  guard let storedIndex = stored.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Вкладка не найдена") }
  stored.remove(at: storedIndex)
  let offset = destination - lower, insertion: Int
  if offset < remainingGroup.count, let next = stored.firstIndex(where: { $0.id == remainingGroup[offset].id }) {
   insertion = next
  } else if let last = remainingGroup.last, let previous = stored.firstIndex(where: { $0.id == last.id }) {
   insertion = previous + 1
  } else { throw BrowserFailure(message: "Не удалось определить положение вкладки") }
  stored.insert(tab, at: insertion)
  tabs = stored; scheduleSave(); coordinator?.layout(); return destination
 }
 func pin(_ id: String) {
  guard let tab = tabs.first(where: { $0.id == id }) else { return }
  do { try setTabPinned(id, pinned: !tab.pinned) } catch { status = error.localizedDescription }
 }
 var liveInstances: [BrowserInstance] {
  var result = tabs.filter(\.live).map(\.instance)
  result.append(contentsOf: miniAppPages.values.filter(\.live).map(\.instance))
  if panelLive { result.append(BrowserInstance(id: "panel-\(profile)", generation: panelGeneration)) }
  if engineControlLive { result.append(BrowserInstance(id: engineControlID, generation: engineControlGeneration)) }
  if let coreSettingsWorker { result.append(coreSettingsWorker) }
  return result
 }
 func processCloseProgress(_ progress: CloseProgress) {
  if let next = progress.next { TAEngineClose(next.id) }
  if let completed = progress.completed {
   switch completed {
   case .quit: finalizingQuit = true; TAEngineQuit()
   case .profile(let target):
    save(); navigationEvents.removeAll(); profile = target
    threatProtection.dismissDownloadWarning()
    elementSnapshots.removeAll()
    if !AppConfiguration.isPrivate { AppConfiguration.defaults.set(target, forKey: "TAIGA.profile") }
    cancelVoiceAttempt(); chatCapturing = false; chatInMiniApp = false; chatVoiceAfterBootstrap = false; focusedAuxiliary = nil; chatPageURL = AppConfiguration.chatGPTURL; miniAppPages = [:]; activeMiniAppID = nil; pendingMiniAppRemoval = []
    panelLive = false; panelGeneration = UUID().uuidString; chatOpen = false; installedExtensions = []; engineControlGeneration = UUID().uuidString; extensionsReady = !engine.usesPersistentExtensions; siteSearchCatalog = nil; restore(); loadMiniApps(); startEngineControl(); select(selected)
   }
  }
 }
 func browserClosed(_ instance: BrowserInstance) {
  elementSnapshots.removeValue(forKey: instance)
  compactPageURLs.removeValue(forKey: instance); compactPagePreparing.remove(instance)
  let tab = tabs.first { $0.id == instance.id && $0.generation == instance.generation }
  let panel = instance.id == "panel-\(profile)" && instance.generation == panelGeneration
  let root = engineControlLive && instance.id == engineControlID && instance.generation == engineControlGeneration
  let mini = miniAppPages.values.contains { $0.instance == instance }
  let settings = coreSettingsWorker == instance
  guard tab != nil || panel || root || mini || settings else { return }
  for key in callbackOwners.filter({ $0.value == instance }).map(\.key) { callbackOwners.removeValue(forKey: key); callbacks.removeValue(forKey: key)?(.failure(BrowserFailure(message: "Вкладка закрыта"))) }
  eventSubscriptions.remove(instance); protocolEvents.removeValue(forKey: instance.id)
  cancelTranslation(tab: instance.id)
  let progress = closeCoordinator.closed(instance)
  if focusedAuxiliary == instance { focusedAuxiliary = nil }
  if let tab {
   tab.controlWake?.cancel()
   tab.live = false; tab.frozen = false; tab.retainedDiscarded = false; tab.capturing = false; tab.audioContexts.removeAll()
   tab.translationFrames.removeAll(); tab.translationFrameSessions.removeAll(); tab.translationAttachmentConfigured.removeAll()
   if progress.purpose == .suspension {
    tab.translationMemoryURL = tab.url
    tab.generation = UUID().uuidString
    if tab.id == selected && progress.completed == nil && !isTransitioning {
     let owner = profile, generation = tab.generation
     DispatchQueue.main.async { [weak self, weak tab] in
      guard let self, let tab, self.profile == owner, self.selected == tab.id,
       !self.isTransitioning, !tab.live, tab.generation == generation else { return }
      self.select(tab.id)
     }
    }
   }
   if progress.purpose == nil || progress.purpose == .tab { removeTab(tab.id) }
  }
  if mini { _ = miniAppClosed(instance, cancelled: false, unloaded: progress.purpose == .tab) }
  if settings { coreSettingsWorker = nil; coreSettingsReady = false; processCloseProgress(progress); return }
  if panel {
   chatCapturing = false; cancelVoiceAttempt(); panelLive = false; chatOpen = false; panelGeneration = UUID().uuidString
   if case .switchMiniApp(let id, let onRight)? = progress.purpose, progress.completed == nil, !isTransitioning {
    do { try openMiniApp(id, onRight: onRight) } catch { status = error.localizedDescription }
   }
  }
  if root {
   engineControlLive = false; extensionsLoading = false
   if let operation = deferredCloseOperation { deferredCloseOperation = nil; requestTransition(operation) }
   if progress.completed == nil && !isTransitioning { extensionsReady = true; status = "Управление расширениями недоступно до перезапуска"; select(selected) }
  }
  coordinator?.layout(); processCloseProgress(progress); scheduleSave()
 }
 func browserCloseCancelled(_ instance: BrowserInstance, url: String?, applicationQuit: Bool) {
  let knownTab = tabs.contains { $0.instance == instance && $0.live }
  let knownPanel = panelLive && instance.id == "panel-\(profile)" && instance.generation == panelGeneration
  let knownMini = miniAppPages.values.contains { $0.instance == instance && $0.live }
  guard knownTab || knownPanel || knownMini || (finalizingQuit && applicationQuit) else { return }
  let progress = closeCoordinator.cancel(instance)
  let abortedFinalQuit = finalizingQuit; finalizingQuit = false
  if knownMini { _ = miniAppClosed(instance, cancelled: true) }
  if knownPanel { chatOpen = true; coordinator?.layout() }
  if let tab = tabs.first(where: { $0.instance == instance }) {
   if progress.purpose == .suspension { tab.restorePosition = nil }
   if let url, !url.isEmpty { tab.url = url }
   if progress.cancelled != nil || abortedFinalQuit { select(tab.id) }
   else if tab.id == selected { address = tab.displayAddress }
  }
  if progress.cancelled != nil || abortedFinalQuit { status = "Закрытие отменено" }
  scheduleSave()
 }
 func switchProfile(_ id: String) {
  guard !isTransitioning, id != profile, Self.profiles.contains(where: { $0.0 == id }) else { return }
  library = nil; tabHistoryPopoverOpen = false; navigationRequests.removeAll()
  coordinator?.stopSpeech()
  cancelTranslation()
  save(); requestTransition(.profile(id))
 }
 @discardableResult func handleShortcut(key: Int, modifiers: ShortcutModifiers) -> Bool {
  guard let shortcut = BrowserShortcut.resolve(key: key, modifiers: modifiers) else { return false }
  if nativeSheet != nil || coordinator?.hasAttachedSheet == true {
   if shortcut == .close {
    if let nativeSheet { nativeSheet.dismiss() } else { coordinator?.cancelAttachedSheet() }
   } else if shortcut == .quit { quit() }
   return true
  }
  switch shortcut {
  case .quit: quit()
  case .newTab: newTab()
  case .privateWindow: coordinator?.privateWindowAction()
  case .tabOverview: NotificationCenter.default.post(name: .taigaShowTabOverview, object: self)
  case .newGroup: NotificationCenter.default.post(name: .taigaNewTabGroup, object: self)
  case .selectGroup(let index):
   if index == 8, let group = tabGroups.last { selectTabGroup(group.id) }
   else if tabGroups.indices.contains(index) { selectTabGroup(tabGroups[index].id) }
  case .selectTab(let index):
   let candidates = ordered.filter { closeCoordinator.intents[$0.instance] == nil }
   if index == 8, let last = candidates.last { select(last.id) }
   else if candidates.indices.contains(index) { select(candidates[index].id) }
  case .textEditor: coordinator?.textEditorAction()
  case .nextTab, .previousTab:
   guard !isTransitioning, !closing else { return true }
   let candidates = ordered.filter { closeCoordinator.intents[$0.instance] == nil }
   guard !candidates.isEmpty else { return true }
   let offset = shortcut == .nextTab ? 1 : -1
   let index = candidates.firstIndex(where: { $0.id == selected }) ?? (offset > 0 ? -1 : 0)
   select(candidates[(index + offset + candidates.count) % candidates.count].id)
  case .reopen: reopenClosedTab()
  case .close: if let coordinator { coordinator.closeAction() } else if !closeFocusedAuxiliary() { close(selected) }
  case .openFile: coordinator?.openFileAction()
  case .address: focusedAuxiliary = nil; coordinator?.window.makeKeyAndOrderFront(nil); NotificationCenter.default.post(name: .taigaFocusAddress, object: nil)
  case .reload: commandAction(2)
  case .hardReload: commandAction(6)
  case .stopLoading: commandAction(3)
  case .reader: toggleReader()
  case .bookmark: bookmark()
  case .bookmarks: coordinator?.showBookmarks()
  case .bookmarkAll: bookmarkOpenTabs()
  case .bookmarkBar: preferences.showBookmarks.toggle(); preferencesChanged()
  case .history: coordinator?.historyAction()
  case .downloads: coordinator?.showDownloads()
  case .home: openHomePage()
  case .viewSource: showPageSource()
  case .settings: showSettings()
  case .find: coordinator?.findAction()
  case .findNext: coordinator?.findNextAction()
  case .findPrevious: coordinator?.findPreviousAction()
  case .clearBrowsingData: newTab("taiga://settings/clearBrowserData")
  case .printPage: commandAction(5)
  case .developerTools: commandAction(4)
  case .fullscreen: coordinator?.fullscreenAction()
  case .zoomIn: commandAction(7)
  case .zoomOut: commandAction(8)
  case .zoomReset: commandAction(9)
  }
  return true
 }
 func action(_ action: Int) {
  dismissLibrary()
  focusedAuxiliary = nil
  guard let tab = current else { return }
  if action == 0, tab.blockedHost != nil { dismissThreatWarning(); return }
  if tab.live { TAEngineAction(tab.id, Int32(action)) }
 }
 func showPageSource() {
  guard let page = current, !page.isNewTab, !page.url.hasPrefix("view-source:") else { return }
  newTab("view-source:" + page.url)
 }
 func openHomePage() {
  if preferences.homePage == "taiga://newtab" { newTab() }
  else { navigate(preferences.homePage.isEmpty ? "https://ya.ru/" : preferences.homePage) }
 }
 func bookmark() { guard bookmarkStoreError == nil, let t = current, !t.isNewTab, !t.isExtensionApproval else { return }; if !bookmarks.contains(where: { $0.url == t.url }) { bookmarks.append(Bookmark(title: t.title, url: t.url)); scheduleSave() } }
 func toggleChat() { guard !isTransitioning else { return }; if chatOpen { closeChatPane() } else { openChat() } }
 func preferencesChanged() { scheduleSave(); coordinator?.updateAppearance(); coordinator?.layout() }
 func selectSearchEngine(_ name: String) {
  guard let index = ["yandex", "google", "duckduckgo"].firstIndex(of: name) else { return }
  preferences.searchEngine = name
  TAEngineSetSearchProvider(profile, Int32(index))
  preferencesChanged()
 }
 func currentSearchEngine() -> String {
  guard let template = TAEngineCopySearchTemplate(profile) else { return preferences.searchEngine }
  defer { free(template) }
  let address = String(cString: template).replacingOccurrences(of: "{google:baseURL}", with: "https://www.google.com/").replacingOccurrences(of: "{searchTerms}", with: "query")
  let host = URL(string: address)?.host ?? ""
  if host == "yandex.ru" || host == "ya.ru" { return "yandex" }
  if host == "www.google.com" || host == "google.com" { return "google" }
  if host == "duckduckgo.com" { return "duckduckgo" }
  return "custom"
 }
 func applyPreferences(_ fields: [String: Any]) async throws {
  let previous = preferences
  var next = try previous.applying(fields)
  if fields["wallpaper"] != nil, !next.wallpaper.isEmpty, next.wallpaper != previous.wallpaper {
   let source = URL(fileURLWithPath: next.wallpaper)
   let jpeg = try await Task.detached(priority: .userInitiated) { try WallpaperImage.prepare(source) }.value
   guard preferences == previous, !closing else { throw PreferencesError(message: "Настройки изменились во время загрузки фона. Повтори запрос.") }
   let destination = directory.appendingPathComponent("wallpaper.jpg")
   try jpeg.write(to: destination, options: .atomic)
   try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
   next.wallpaper = destination.path
  }
  guard !closing else { throw PreferencesError(message: "Браузер закрывается") }
  preferences = next
  if fields.keys.allSatisfy({ ["clock", "clockUsesPageFrost", "startPageFrost"].contains($0) }) { scheduleSave(); return }
  if fields["searchEngine"] != nil { selectSearchEngine(next.searchEngine) }
  else { preferencesChanged() }
  if fields["wallpaper"] != nil || fields["wallpaperPreset"] != nil || fields["wallpaperSeason"] != nil || previous.shade != next.shade { coordinator?.refreshWallpaper(reload: fields["wallpaper"] != nil) }
 }
 func chooseWallpaper() {
  let panel = NSOpenPanel(); panel.allowedContentTypes = [.jpeg, .png, .heic, .webP]; panel.canChooseDirectories = false
  panel.begin { [weak self] response in
   guard response == .OK, let self, let url = panel.url else { return }
   Task { do { try await self.applyPreferences(["wallpaper": url.path]) } catch { self.status = error.localizedDescription } }
  }
 }
 func nextDevToolsRequest() -> Int32 { request += 1; return Int32(request) }
 func preparePointerInput(_ id: String) async throws {
  if TAEngineAwaitsFirstEmbeddedShow(id), let owner = liveInstances.first(where: { $0.id == id }) {
   // A never-shown page needs a compositor frame for pointer hit testing.
   _ = try await devtools(id, "Page.captureScreenshot", ["format": "jpeg", "quality": 0, "captureBeyondViewport": false], timeout: 5)
   guard liveInstances.contains(owner) else { throw BrowserFailure(message: "Вкладка изменилась во время подготовки клика") }
  }
 }
 private func requestFrameForPendingPointerInput(_ request: Int, owner: BrowserInstance) {
  let revision = pageForControl(owner.id)?.navigationRevision
  DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(160)) { [weak self] in
   guard let self, self.callbackOwners[request] == owner,
         self.pageForControl(owner.id)?.navigationRevision == revision,
         self.closeCoordinator.intents[owner] == nil, !self.isTransitioning, !self.closing,
         TAEnginePointerSurfaceIsHidden(owner.id) else { return }
   // Hidden widgets can queue pointer input until their next compositor frame.
   // Ask for one frame after dispatch. The input itself is sent only once.
   TAEngineDevTools(owner.id, self.nextDevToolsRequest(), "Page.captureScreenshot",
                    #"{"format":"jpeg","quality":0,"captureBeyondViewport":false}"#)
  }
 }
 func devtools(_ tab: String, _ method: String, _ params: [String: Any] = [:], sessionID: String? = nil, encodedParameters: String? = nil, timeout: TimeInterval = 30) async throws -> [String: Any] {
  if let sessionID, sessionID.isEmpty || sessionID.utf8.count > 1024 { throw BrowserFailure(message: "Некорректный идентификатор сессии браузера") }
  guard let owner = liveInstances.first(where: { $0.id == tab }) else { throw BrowserFailure(message: "Вкладка не запущена") }
  guard method == "TAIGA.wakeDiscarded" || pageForControl(tab)?.retainedDiscarded != true else {
   throw BrowserFailure(message: "Выбери вкладку, чтобы разбудить её")
  }
  let requestID = nextDevToolsRequest(), n = Int(requestID)
  callbackOwners[n] = owner
  return try await withCheckedThrowingContinuation { continuation in
   callbacks[n] = { continuation.resume(with: $0) }
   do {
    let json: String
    if let encodedParameters { json = encodedParameters }
    else { json = String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self) }
    if let sessionID { TAEngineDevToolsSession(tab, requestID, sessionID, method, json) }
    else { TAEngineDevTools(tab, requestID, method, json) }
   if method == "Input.dispatchMouseEvent", let event = params["type"] as? String,
      ["mouseMoved", "mouseWheel"].contains(event), TAEnginePointerSurfaceIsHidden(tab) {
    requestFrameForPendingPointerInput(n, owner: owner)
   }
   } catch { callbackOwners.removeValue(forKey: n); callbacks.removeValue(forKey: n)?(.failure(error)) }
   DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.callbackOwners.removeValue(forKey: n); self?.callbacks.removeValue(forKey: n)?(.failure(BrowserFailure(message: "Браузер не ответил за \(Int(timeout)) секунд"))) }
  }
 }
 func evaluate(_ expression: String, tab: String? = nil, contextID: Int? = nil, sessionID: String? = nil, userGesture: Bool = false) async throws -> Any {
  let id = tab ?? selected
  var params: [String: Any] = ["expression": expression, "returnByValue": true, "awaitPromise": true, "userGesture": userGesture]
  if let contextID { params["contextId"] = contextID }
  let result = try await devtools(id, "Runtime.evaluate", params, sessionID: sessionID)
  if let details = result["exceptionDetails"] { throw BrowserFailure(message: "JavaScript: \(details)") }
  return (result["result"] as? [String: Any])?["value"] ?? NSNull()
 }
 func receive(_ event: [String: Any]) {
  let type = event["event"] as? String ?? "", id = event["tab"] as? String ?? ""
  if type == "threat_blocked" { receiveThreatBlock(event); return }
  if type == "threat_download" {
   if event["profile"] as? String == profile, let host = event["host"] as? String {
    threatProtection.noteBlockedDownload(host)
   }
   return
  }
  if type == "open_private_url" {
   if commandTarget?.instance == BrowserInstance(id: id, generation: event["generation"] as? String ?? ""), let url = event["url"] as? String { coordinator?.openPrivateURL(url) }
   return
  }
  if type == "text_editor" {
   if commandTarget?.instance == BrowserInstance(id: id, generation: event["generation"] as? String ?? "") { coordinator?.textEditorAction() }
   return
  }
  if type == "offline_translation" { OfflineTranslation.shared.receive(event); return }
  if type == "open_urls" { openExternalURLs(event["urls"] as? [String] ?? []); return }
  if type == "reopen_window" { coordinator?.showBrowser(); return }
  if type == "created", coreSettingsWorker == BrowserInstance(id: id, generation: event["generation"] as? String ?? "") { coreSettingsReady = true; TAEnginePlace(id, 0, 0, 1, 1, false) }
  if id == engineControlID && event["generation"] as? String == engineControlGeneration && engineControlLive && type == "control_ready" {
   if !extensionsLoading && !extensionsReady { extensionsLoading = true; Task { await bootstrapExtensions() } }
   if engine.features.resumableShutdown { Task { await reconnectDownloads() } }
   return
  }
  if type == "page_fullscreen" {
   let owner = BrowserInstance(id: id, generation: event["generation"] as? String ?? "")
   if liveInstances.contains(owner), let active = event["active"] as? Bool {
    coordinator?.pageFullscreenChanged(owner, active: active)
   }
   return
  }
  if receiveMiniAppEvent(event) { return }
  if type == "navigation" {
   guard let tab = tabs.first(where: { $0.id == id && $0.generation == event["generation"] as? String }) else { return }
   if event["phase"] as? String == "document" {
    coordinator?.stopSpeech(tab: id)
    tab.retainedDiscarded = false
    tab.navigationRevision = UUID()
    return
   }
   if event["phase"] as? String == "request" {
    if tab.blockedHost != nil {
     tab.blockedHost = nil
     if id == selected { address = event["url"] as? String ?? tab.displayAddress }
     DispatchQueue.main.async { [weak self] in self?.coordinator?.layout() }
    }
    if id == selected { selectionRequest = UUID() }
    resumeMemoryPage(tab)
    resetTranslationDocument(tab, restoringMemoryURL: event["url"] as? String)
    if let url = event["url"] as? String, let position = tab.restorePosition, url != position.url {
     tab.restorePosition = nil
    }
   }
   if event["phase"] as? String == "committed" {
    tab.completedPageLoad = UUID()
    tab.documentRevision = UUID()
    restoreScroll(tab)
   }
   var entry = event; entry["time"] = Date().timeIntervalSince1970
   navigationEvents.append(entry); navigationEvents = Array(navigationEvents.suffix(50)); return
  }
  if coordinator?.receiveTextToolsEvent(event) == true { return }
  if type == "devtools_event" {
   let instance = BrowserInstance(id: id, generation: event["generation"] as? String ?? "")
   guard let tab = tabs.first(where: { $0.instance == instance }) ?? miniAppPages.values.first(where: { $0.instance == instance }),
    let method = event["method"] as? String, let payload = event["payload"] as? String, payload.utf8.count <= 65_536,
    let params = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) else { return }
   if let values = params as? [String: Any] {
    tab.memoryFrameContexts.receive(method, parameters: values, sessionID: event["sessionId"] as? String)
    trackTranslationFrameEvent(tab, method: method, params: values, sessionID: event["sessionId"] as? String)
   }
   if method == "WebAudio.contextCreated" || method == "WebAudio.contextChanged", let context = (params as? [String: Any])?["context"] as? [String: Any], let contextID = context["contextId"] as? String {
    if context["contextState"] as? String == "closed" { tab.audioContexts.removeValue(forKey: contextID) }
    else { tab.audioContexts[contextID] = context["contextState"] as? String ?? "unknown" }
   } else if method == "WebAudio.contextWillBeDestroyed", let contextID = (params as? [String: Any])?["contextId"] as? String { tab.audioContexts.removeValue(forKey: contextID) }
   guard eventSubscriptions.contains(instance) else { return }
   var entries = protocolEvents[id] ?? []
   var entry: [String: Any] = ["method": method, "params": params, "time": Date().timeIntervalSince1970]
   if let sessionID = event["sessionId"] as? String { entry["sessionId"] = sessionID }
   entries.append(entry)
   protocolEvents[id] = Array(entries.suffix(200)); return
  }
  if type == "devtools", let n = event["id"] as? Int, let payload = event["payload"] as? String {
   guard callbackOwners[n] == BrowserInstance(id: id, generation: event["generation"] as? String ?? "") else { return }
   callbackOwners.removeValue(forKey: n)
   let data = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] ?? [:]
   callbacks.removeValue(forKey: n)?(event["success"] as? Bool == true ? .success(data) : .failure(ChromiumCommandFailure(message: data["message"] as? String ?? payload))); return
  }
  if type == "closed" || type == "close_cancelled" {
   let instance = BrowserInstance(id: id, generation: event["generation"] as? String ?? "")
   if type == "closed" { browserClosed(instance) } else { browserCloseCancelled(instance, url: event["url"] as? String, applicationQuit: event["applicationQuit"] as? Bool == true) }
   return
  }
  if type == "adopted" {
   guard event["profile"] as? String == profile else { TAEngineClose(id); return }
   guard !tabs.contains(where: { $0.id == id }), let generation = event["generation"] as? String else { return }
   let url = event["url"] as? String ?? "about:blank"
   let tab = BrowserTab(.init(id: id, url: url.isEmpty ? "about:blank" : url, title: URL(string: url)?.host ?? "Новая вкладка", pinned: false))
   tab.generation = generation; tab.live = true; tab.standalone = event["standalone"] as? Bool ?? false
   tab.openerID = event["opener"] as? String; tab.transient = event["transient"] as? Bool ?? false
   tabs.append(tab)
   if isTransitioning {
    if !closeCoordinator.include(tab.instance) { _ = closeCoordinator.request(tab.instance, purpose: .transition); TAEngineClose(tab.id) }
   } else if !extensionsLoading && event["activate"] as? Bool != false { select(tab.id) }
   scheduleSave(); coordinator?.layout(); return
  }
  if type == "download_started" {
   guard let tab = (tabs + Array(miniAppPages.values)).first(where: { $0.id == id && $0.generation == event["generation"] as? String }),
    let source = event["sourceURL"] as? String, tab.url == source else { return }
   let committed = event["committedURL"] as? String ?? "about:blank"
   tab.restorationURL = committed.isEmpty || committed == "about:blank" ? "taiga://newtab" : committed
   scheduleSave(); return
  }
  if type == "download", let n = event["id"] as? Int {
   guard let owner = event["profile"] as? String, Self.profiles.contains(where: { $0.0 == owner }) else { return }
   var items = downloadsByProfile[owner] ?? []
   let nativeStart: String? = (event["nativeStart"] as? String).flatMap { value in
    guard let timestamp = Int64(value), timestamp > 0 else { return nil }
    return value
   }
   let previous = items.first { item in
    guard item.engineID == n else { return false }
    if let nativeStart { return item.nativeStart == nativeStart }
    return item.engineSession == downloadSession && item.nativeStart == nil
   }
   if previous?.removedFromList == true { return }
   let name = event["name"] as? String ?? "Файл"
   let download = Download(id: previous?.id ?? UUID().uuidString, engineID: n, engineSession: downloadSession,
                           name: name == "Файл" ? previous?.name ?? name : name,
                           path: event["path"] as? String ?? "", percent: event["percent"] as? Int ?? -1,
                           complete: event["complete"] as? Bool ?? false, cancelled: event["cancelled"] as? Bool ?? false,
                           paused: event["paused"] as? Bool ?? false, interrupted: event["interrupted"] as? Bool ?? false,
                           resumable: event["resumable"] as? Bool == true ? true : nil, nativeStart: nativeStart,
                           shutdownPaused: event["shutdownPaused"] as? Bool,
                           receivedBytes: (event["receivedBytes"] as? NSNumber)?.int64Value,
                           totalBytes: (event["totalBytes"] as? NSNumber)?.int64Value,
                           sourceHost: previous == nil ? (event["sourceHost"] as? String) : previous?.sourceHost)
   if let index = items.firstIndex(where: { $0.id == download.id }) { items[index] = download }
   else { items.insert(download, at: 0) }
   downloadsByProfile[owner] = items
   if !download.isActive { downloadOrigins.removeValue(forKey: download.id) }
   else if owner == profile, id != engineControlID, event["knownOrigin"] as? Bool == true,
           let generation = event["generation"] as? String {
    let instance = BrowserInstance(id: id, generation: generation)
    if liveInstances.contains(instance) { downloadOrigins[download.id] = instance }
   }
   if previous == nil || !download.isActive || previous?.interrupted != download.interrupted || previous?.paused != download.paused || previous?.path != download.path {
    write(items, "downloads-\(owner).json")
   }
   if !download.isActive, let tab = (tabs + Array(miniAppPages.values)).first(where: { $0.id == id && $0.generation == event["generation"] as? String }), let restored = tab.restorationURL {
    tab.url = restored; tab.restorationURL = nil
    if tab.isNewTab { tab.title = BrowserUI.string("Новая вкладка") }
    if tab.id == selected {
     address = tab.displayAddress
     TAEngineSelect(tab.isNewTab ? "" : tab.id, nil, 0)
    }
    coordinator?.layout(); scheduleSave()
   }
   return
  }
  if type == "command", let key = event["key"] as? Int {
   let instance = BrowserInstance(id: id, generation: event["generation"] as? String ?? "")
   guard liveInstances.contains(instance) else { return }
   if miniAppPages.values.contains(where: { $0.instance == instance }) || (id == "panel-\(profile)" && instance.generation == panelGeneration) { focusedAuxiliary = instance }
   _ = handleShortcut(key: key, modifiers: .init(rawValue: event["modifiers"] as? Int ?? 1)); return
  }
  if type == "window" { coordinator?.layout(); return }
  guard let t = tabs.first(where: { $0.id == id }), event["generation"] as? String == t.generation else { return }
  switch type {
  case "created": if t.muted { TAEngineSetAudioMuted(t.id, true) }
  case "capture": t.capturing = event["active"] as? Bool ?? true
  case "activation":
   guard engine.features.nativeTabActivation else { return }
   let request = UUID(), owner = profile, instance = t.instance
   selectionRequest = request
   // Chromium delivers this inside its activation API/observer stack. Wait
   // for that stack to unwind, and preserve any newer explicit selection.
   DispatchQueue.main.async { [weak self] in
    guard let self, self.selectionRequest == request, self.profile == owner,
     !self.isTransitioning, !self.closing,
     self.closeCoordinator.intents[instance] == nil,
     let target = self.tabs.first(where: { $0.instance == instance }), target.live else { return }
    self.select(target.id)
   }
  case "focus":
   focusedAuxiliary = nil
   // Native close/focus restoration must not undo a newer user selection.
   // Outside that close window, keep normal Chromium/extension activation.
   let closingTab = closeCoordinator.intents.values.contains(.tab)
   if selected != id && !isTransitioning && closeCoordinator.intents[t.instance] == nil && (t.standalone || (!engine.features.nativeTabActivation && !closingTab)) { select(id) }
  case "navigation_restore":
   t.hasRestoredNavigation = event["restored"] as? Bool == true
   t.navigationCheckpointPending = t.hasRestoredNavigation
  case "url":
   guard t.blockedHost == nil else { return }
   let url = event["value"] as? String ?? t.url
   if url != t.url { cancelTranslation(tab: id); coordinator?.stopSpeech(tab: id) }
   if URL(string: t.url)?.host != URL(string: url)?.host { t.faviconData = nil; t.favicon = nil }
   t.url = url; t.restorationURL = nil; if selected == id { address = t.displayAddress }
   t.navigationCheckpointPending = true
  case "favicon":
   guard event["pageURL"] as? String == t.url, let encoded = event["data"] as? String, encoded.utf8.count <= 90_000 else { return }
   if encoded.isEmpty { t.faviconData = nil; t.favicon = nil }
   else if let data = Data(base64Encoded: encoded), data.count <= 65_536, let image = NSImage(data: data) { t.faviconData = data; t.favicon = image }
  case "title": t.title = event["value"] as? String ?? t.title
   if t.back || t.forward || t.navigationTrail != nil { t.navigationCheckpointPending = true }
  case "loading": t.loading = event["loading"] as? Bool ?? false; t.back = event["back"] as? Bool ?? false; t.forward = event["forward"] as? Bool ?? false
   if !t.loading && t.muted { TAEngineSetAudioMuted(t.id, true) }
   if !t.loading { t.navigationCheckpointPending = true; coordinator?.installTextTools(t.instance); coordinator?.internalPages.refresh(t.instance) }
   if !t.loading && canAutoTranslatePage(t) && !t.translationAutoChecked && !t.translationSuppressed { Task { await prepareTranslation(tab: t, automatic: true) } }
  case "popup": if let url = event["url"] as? String { newTab(url) }
  case "error": t.error = event["value"] as? String; status = t.error ?? ""; if event["creationFailed"] as? Bool == true { t.live = false }
  default: break
  }
  scheduleSave()
 }
 func sleepIdleTabs() {
  guard preferences.sleepMinutes > 0 else { return }
  if retryMemoryPressureRelief() { return }
  Task { _ = await trimMemory() }
 }
 func showSettings() { coordinator?.showSettings() }
 func showAppearanceSettings() {
  settingsSection = "appearance"; settingsRoute = UUID()
  showSettings()
 }
 func showAssistantSettings() {
  settingsSection = "agent"; settingsRoute = UUID()
  showSettings()
 }
 func quit() {
  guard !isTransitioning else { return }
  library = nil; tabHistoryPopoverOpen = false; navigationRequests.removeAll()
  coordinator?.stopSpeech()
  if coordinator?.closePrivateWindowsBeforeQuit() == true { return }
  cancelTranslation()
  saveTask?.cancel(); save()
  requestTransition(.quit)
 }
 func didExit() {
  trackerProtection.stop()
  threatProtection.stop()
  saveTask?.cancel(); save()
  for (owner, items) in downloadsByProfile where items.contains(where: { $0.isActive && $0.engineSession == downloadSession }) {
   write(items, "downloads-\(owner).json")
  }
  closing = true; control?.stop(); sleepTimer?.invalidate(); setPageTranslationExposed(false)
  memoryPressureSource?.cancel(); memoryPressureSource = nil; memoryPressureLevel = nil; memoryPressureQueue.reset()
 }

}
