import Foundation

extension BrowserModel {
 func startEngineControl() {
  guard !AppConfiguration.isPrivate, engine.usesPersistentExtensions, !engineControlLive else { return }
  engineControlLive = true
  TAEngineCreate(engineControlID, profile, "about:blank", engineControlGeneration)
 }
 func reconnectDownloads() async {
  let owner = profile
  let control = BrowserInstance(id: engineControlID, generation: engineControlGeneration)
  let candidates = downloads.compactMap { item -> (id: Int, start: String, path: String)? in
   guard !item.complete, !item.cancelled, item.engineSession != downloadSession,
         let start = item.nativeStart, item.path.hasPrefix("/") else { return nil }
   return (item.engineID, start, item.path)
  }
  guard !candidates.isEmpty else { return }
  let existing = await Task.detached(priority: .utility) {
   candidates.filter { candidate in
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
    let values = try? URL(fileURLWithPath: candidate.path).resourceValues(forKeys: keys)
    return values?.isRegularFile == true && values?.isSymbolicLink == false
   }
  }.value
  guard !existing.isEmpty else { return }
  for offset in stride(from: 0, to: existing.count, by: 256) {
   let rows = existing[offset..<min(offset + 256, existing.count)].map {
    ["id": $0.id, "start": $0.start, "path": $0.path] as [String: Any]
   }
   var ready = false
   for _ in 0..<32 {
    guard profile == owner, liveInstances.contains(control), !isTransitioning, !closing else { return }
    guard let reply = try? await devtools(control.id, "TAIGA.reconnectDownloads", ["downloads": rows], timeout: 2) else { return }
    if reply["ready"] as? Bool == true { ready = true; break }
    try? await Task.sleep(for: .milliseconds(250))
   }
   if !ready { return }
  }
 }
 func requestTransition(_ operation: CloseOperation) {
  if extensionPackageBusy {
   deferredCloseOperation = operation
   if extensionPackageJob?.status == .downloading { extensionPackageTask?.cancel() }
   return
  }
  if extensionsLoading || historyImportBusy { deferredCloseOperation = operation; return }
  processCloseProgress(closeCoordinator.begin(operation, instances: liveInstances))
 }
 func bootstrapExtensions(explicitSources: Set<String> = []) async {
  let instance = BrowserInstance(id: engineControlID, generation: engineControlGeneration), owner = profile
  func isCurrent() -> Bool { engineControlLive && profile == owner && engineControlGeneration == instance.generation }
  defer {
   if isCurrent() {
    extensionsLoading = false; extensionsReady = true
    if let operation = deferredCloseOperation {
     deferredCloseOperation = nil; requestTransition(operation)
    } else {
     select(selected)
     resumeAuxiliaryAfterBootstrap()
    }
   }
  }
  do {
   let paths: [String] = read("extensions.json") ?? []
   let bundled = Bundle.main.url(forResource: "VOT", withExtension: nil)
   let cache = directory.appendingPathComponent("BundledExtensions/VOT")
   let unpacked = directory.appendingPathComponent("UnpackedExtensions")
   let fdmPublicTransfer = engine.features.fdmPublicTransfer
   let packages = try await Task.detached(priority: .utility) { () throws -> [ExtensionPackage] in
    var publicPaths = paths
    if let bundled, FileManager.default.fileExists(atPath: bundled.appendingPathComponent("manifest.json").path) {
     try ExtensionCodeStore.synchronizeBundle(source: bundled, destination: cache); publicPaths.append(cache.path)
    }
    var seen = Set<String>()
    let packages = try publicPaths.reversed().compactMap { path -> ExtensionPackage? in
     let folder = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
     guard seen.insert(folder.path).inserted else { return nil }
     guard let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any], manifest["manifest_version"] as? Int == 3, let version = manifest["version"] as? String else { throw BrowserFailure(message: "Нужен пакет расширения Manifest V3: \(folder.lastPathComponent)") }
     let id = (manifest["key"] as? String).flatMap(ExtensionIdentity.fromPublicKey)
     let destination = unpacked.appendingPathComponent(ExtensionCodeStore.cacheKey(folder))
     let worker = fdmPublicTransfer && id == FDMRequest.extensionID && version == "0.3.5"
      ? try FDMAutomaticFallback.worker(in: folder) : nil
     try ExtensionCodeStore.synchronizeBundle(source: folder, destination: destination, replacing: worker)
     return ExtensionPackage(path: destination.path, version: version, fingerprint: try ExtensionCodeStore.fingerprint(destination), id: id, pinned: folder.path == cache.standardizedFileURL.resolvingSymlinksInPath().path, explicit: explicitSources.contains(folder.path))
    }.reversed()
    return ExtensionCodeStore.preferredPackages(Array(packages))
   }.value
   guard isCurrent(), deferredCloseOperation == nil else { return }
   let response = try await devtools(instance.id, "Extensions.getExtensions")
   guard isCurrent(), deferredCloseOperation == nil else { return }
   let data = try JSONSerialization.data(withJSONObject: response["extensions"] ?? [])
   installedExtensions = try JSONDecoder().decode([InstalledExtensionInfo].self, from: data)
   var fingerprints: [String: String] = read("extension-code-\(owner).json") ?? [:]
   for package in packages {
    guard isCurrent(), deferredCloseOperation == nil else { return }
    // An identity removed under another registered path stays removed when
    // duplicate selection starts preferring a newer copy of that same ID.
    let recorded = fingerprints[package.path] ?? package.priorPaths.lazy.compactMap { fingerprints[$0] }.first
    guard ExtensionCodeStore.needsLoad(path: package.path, version: package.version, fingerprint: package.fingerprint, recorded: recorded, installed: installedExtensions, id: package.id, pinned: package.pinned, explicit: package.explicit) else { continue }
    do {
     _ = try await devtools(instance.id, "Extensions.loadUnpacked", ["path": package.path])
     guard isCurrent() else { return }
     fingerprints[package.path] = package.fingerprint; write(fingerprints, "extension-code-\(owner).json")
    } catch { if isCurrent() { status = "Не удалось загрузить \(URL(fileURLWithPath: package.path).lastPathComponent): \(error.localizedDescription)" } }
   }
   guard isCurrent(), deferredCloseOperation == nil else { return }
   let final = try await devtools(instance.id, "Extensions.getExtensions")
   guard isCurrent() else { return }
   installedExtensions = try JSONDecoder().decode([InstalledExtensionInfo].self, from: JSONSerialization.data(withJSONObject: final["extensions"] ?? []))
  } catch { if isCurrent() { status = "Расширения: \(error.localizedDescription)" } }
 }
}
