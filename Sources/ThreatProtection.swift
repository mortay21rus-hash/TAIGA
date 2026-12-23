import Foundation
import Observation

@MainActor @Observable final class ThreatProtection {
 enum ListKind { case threats, trackers }
 private let kind: ListKind
 private let key: String
 private nonisolated static let maximumBytes = 8 * 1024 * 1024
 private static let refreshInterval: TimeInterval = 12 * 60 * 60
 private static let trackerSources = [
  URL(string: "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/light-onlydomains.txt")!,
  URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/light-onlydomains.txt")!,
 ]
 private static let sources = [
  URL(string: "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.mini-onlydomains.txt")!,
  URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/tif.mini-onlydomains.txt")!,
 ]

 let canChange = !AppConfiguration.isPrivate
 let canRefresh: Bool
 private let automatic: Bool
 private let cache: URL
 private let defaults = AppConfiguration.defaults
 private(set) var enabled: Bool
 private(set) var count = 0
 private(set) var lastUpdated: Date?
 private(set) var updating = false
 private(set) var updateFailed = false
 private(set) var lastBlockedDownloadHost: String?
 @ObservationIgnored private var lastAttempt: Date?
 @ObservationIgnored private var observedCacheDate: Date?
 @ObservationIgnored private var download: Task<Void, Never>?

 init(directory: URL, kind: ListKind = .threats) {
  self.kind = kind
  key = kind == .threats ? "TAIGA.threatProtection" : "TAIGA.trackerProtection"
  let environment = ProcessInfo.processInfo.environment
  let bundle = Bundle.main.bundleIdentifier
  let installed = bundle == "app.taiga.browser" || AppConfiguration.isDedicatedAgent
  let normalLocation = environment["TAIGA_DATA_DIR"] == nil
  let test = environment["TAIGA_DEFAULTS_SUITE"]?.hasPrefix("app.taiga.qa.") == true
  let root = installed && normalLocation
   ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("app.taiga.protection", isDirectory: true)
   : directory.appendingPathComponent("ThreatProtection", isDirectory: true)
  cache = root.appendingPathComponent(kind == .threats ? "domains.txt" : "trackers.txt")
  enabled = AppConfiguration.defaults.object(forKey: key) as? Bool ?? true
  canRefresh = !AppConfiguration.isPrivate && !test && (installed || bundle == "app.taiga.browser.dev")
  automatic = canRefresh && installed && normalLocation
 }

 func tick() {
  guard enabled else { return }
  loadCache()
  guard automatic, download == nil,
        lastUpdated.map({ Date().timeIntervalSince($0) >= Self.refreshInterval }) ?? true,
        lastAttempt.map({ Date().timeIntervalSince($0) >= 60 * 60 }) ?? true else { return }
  refresh()
 }

 func setEnabled(_ next: Bool) {
  guard canChange, enabled != next else { return }
  defaults.set(next, forKey: key)
  enabled = next
  if next {
   lastAttempt = nil
   tick()
  } else {
   stop()
   dismissDownloadWarning()
   if kind == .threats { TAEngineClearThreatDomains() } else { TAEngineClearTrackerDomains() }
   count = 0
   lastUpdated = nil
   observedCacheDate = nil
   updateFailed = false
  }
 }

 func stop() { download?.cancel() }

 func noteBlockedDownload(_ host: String) {
  guard enabled, !host.isEmpty, host.utf8.count <= 253 else { return }
  lastBlockedDownloadHost = host
 }

 func dismissDownloadWarning() { lastBlockedDownloadHost = nil }

 func refresh() {
  guard canRefresh, enabled, download == nil else { return }
  updating = true
  updateFailed = false
  lastAttempt = Date()
  download = Task { [weak self] in
   guard let self else { return }
   defer { self.download = nil; self.updating = false }
   for url in self.kind == .threats ? Self.sources : Self.trackerSources {
    do {
     let data = try await TranslationAssetDownload.download(from: url, bytes: Self.maximumBytes, progress: { _ in }) { file in
      try SessionImportStore.readFile(file, limit: Self.maximumBytes, cancellable: false)
     }
     guard !Task.isCancelled, self.enabled else { return }
     guard self.replaceList(data, date: Date()) else { continue }
     do {
      let folder = self.cache.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let metadata = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard metadata.isDirectory == true, metadata.isSymbolicLink != true else { throw CocoaError(.fileWriteInvalidFileName) }
      try data.write(to: self.cache, options: .atomic)
      self.observedCacheDate = self.cacheDate()
     } catch { self.updateFailed = true }
     return
    } catch {
     if Task.isCancelled { return }
    }
   }
   self.updateFailed = true
  }
 }

 private func cacheDate() -> Date? {
  let file = URL(fileURLWithPath: cache.path)
  guard let metadata = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
        metadata.isRegularFile == true, metadata.isSymbolicLink != true else { return nil }
  return metadata.contentModificationDate
 }

 private func loadCache() {
  guard let modified = cacheDate(), modified != observedCacheDate else { return }
  observedCacheDate = modified
  guard let data = try? SessionImportStore.readFile(cache, limit: Self.maximumBytes, cancellable: false),
        replaceList(data, date: modified) else { return }
  updateFailed = false
 }

 @discardableResult private func replaceList(_ data: Data, date: Date) -> Bool {
  let parsed = data.withUnsafeBytes { bytes in
   let address = bytes.baseAddress?.assumingMemoryBound(to: CChar.self)
   return kind == .threats
    ? TAEngineReplaceThreatDomains(address, Int32(bytes.count))
    : TAEngineReplaceTrackerDomains(address, Int32(bytes.count))
  }
  guard parsed > 0 else { return false }
  count = Int(parsed)
  lastUpdated = date
  return true
 }

 var status: [String: Any] {
  var result: [String: Any] = ["enabled": enabled, "activeDomains": count, "updating": updating,
                               "updateFailed": updateFailed, "canRefresh": canRefresh]
  if let lastUpdated { result["updatedAt"] = lastUpdated.timeIntervalSince1970 }
  if let lastBlockedDownloadHost { result["lastBlockedDownloadHost"] = lastBlockedDownloadHost }
  return result
 }
}

extension BrowserModel {
 func receiveThreatBlock(_ event: [String: Any]) {
  guard let id = event["tab"] as? String, let generation = event["generation"] as? String,
        let host = event["host"] as? String, !host.isEmpty,
        let previous = event["previousURL"] as? String else { return }
  let instance = BrowserInstance(id: id, generation: generation)
  let safePage = previous.isEmpty || previous == "about:blank" ? "taiga://newtab" : BrowserAddress.canonicalTabURL(previous)
  if instance == chatPanelInstance, panelLive {
   chatBlockedHost = host
   chatPageURL = safePage
  } else if let tab = (tabs + Array(miniAppPages.values)).first(where: { $0.instance == instance }) {
   tab.blockedHost = host
   tab.url = safePage
   tab.restorationURL = nil
   tab.loading = false
   tab.error = nil
   if tab.isNewTab { tab.title = BrowserUI.string("Новая вкладка"); tab.favicon = nil; tab.faviconData = nil }
   if selected == tab.id { address = tab.displayAddress }
   if tabs.contains(where: { $0 === tab }) { scheduleSave() }
  }
  coordinator?.layout()
 }

 func dismissThreatWarning() {
  guard let tab = current, tab.blockedHost != nil else { return }
  tab.blockedHost = nil
  select(tab.id)
 }

 var auxiliaryThreatHost: String? {
  if chatOpen { return chatBlockedHost }
  guard let id = activeMiniAppID else { return nil }
  return miniAppPages[id]?.blockedHost
 }

 func dismissAuxiliaryThreatWarning() {
  if chatOpen {
   if chatPageURL == "taiga://newtab" { closeChatPane() }
   else { chatBlockedHost = nil; coordinator?.layout() }
  } else if let id = activeMiniAppID, let page = miniAppPages[id] {
   if page.isNewTab { toggleMiniApp(id) }
   else { page.blockedHost = nil; coordinator?.layout() }
  }
 }
}
