import Foundation

struct ExtensionUpdateInfo: Encodable, Identifiable, Sendable {
 enum State: String, Encodable, Sendable { case available, current, installedNewer, unlisted, failed }
 let id: String
 let name: String
 let installedVersion: String
 let storeVersion: String?
 let state: State

 init(_ extensionInfo: InstalledExtensionInfo, storeVersion: String?, state: State) {
  id = extensionInfo.id
  name = extensionInfo.name
  installedVersion = extensionInfo.version
  self.storeVersion = storeVersion
  self.state = state
 }
}

struct ExtensionUpdateSnapshot: Sendable {
 let profile: String
 let generation: String
 let items: [ExtensionUpdateInfo]
}

private enum ExtensionUpdateCatalog {
 static func supports(_ item: InstalledExtensionInfo, unpackedRoot: URL) -> Bool {
  guard item.enabled, ExtensionStoreRequest.validID(item.id), item.id != ExtensionIdentity.bundledVideoTranslatorID else { return false }
  if item.unpacked == false { return true }
  let folder = URL(fileURLWithPath: item.path, isDirectory: true).standardizedFileURL
  guard folder.deletingLastPathComponent().path == unpackedRoot.path else { return false }
  let manifest = folder.appending(path: "manifest.json")
  guard manifest.resolvingSymlinksInPath().path == manifest.path,
        let values = try? manifest.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
        let size = values.fileSize, (1...1024 * 1024).contains(size), let data = try? Data(contentsOf: manifest),
        let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
        manifest["manifest_version"] as? Int == 3, manifest["update_url"] as? String == ExtensionStoreRequest.endpoint,
        let key = manifest["key"] as? String, ExtensionIdentity.fromPublicKey(key) == item.id else { return false }
  return true
 }

 static func check(_ items: [InstalledExtensionInfo], engineVersion: String, unpackedRoot: URL) async -> [ExtensionUpdateInfo] {
  let items = items.filter { supports($0, unpackedRoot: unpackedRoot) }
  return await withTaskGroup(of: (Int, ExtensionUpdateInfo).self) { group in
   var results: [(Int, ExtensionUpdateInfo)] = []
   for (index, item) in items.enumerated() {
    if index >= 4, let result = await group.next() { results.append(result) }
    guard !Task.isCancelled else { break }
    group.addTask { (index, await check(item, engineVersion: engineVersion)) }
   }
   for await result in group { results.append(result) }
   return results.sorted { $0.0 < $1.0 }.map(\.1)
  }
 }

 private static func check(_ item: InstalledExtensionInfo, engineVersion: String) async -> ExtensionUpdateInfo {
  do {
   let request = try ExtensionStoreRequest(item.id, chromiumVersion: engineVersion)
   guard let version = try await ExtensionStoreVersion.latest(for: request) else { return .init(item, storeVersion: nil, state: .unlisted) }
   guard let current = ExtensionCodeStore.versionComponents(item.version), let remote = ExtensionCodeStore.versionComponents(version)
   else { return .init(item, storeVersion: version, state: .failed) }
   let state: ExtensionUpdateInfo.State = if current == remote { .current }
   else if current.lexicographicallyPrecedes(remote) { .available }
   else { .installedNewer }
   return .init(item, storeVersion: version, state: state)
  } catch { return .init(item, storeVersion: nil, state: .failed) }
 }
}

extension BrowserModel {
 private var managedUnpackedDirectory: URL {
  directory.appending(path: "UnpackedExtensions", directoryHint: .isDirectory).standardizedFileURL
 }

 func checkExtensionUpdates() async throws -> ExtensionUpdateSnapshot {
  guard !AppConfiguration.isPrivate, engine.features.verifiedPackageInstalls, extensionsReady, engineControlLive,
        !extensionPackageBusy, !extensionsLoading, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Проверка доступна после загрузки расширений в обычном окне.")
  }
  let owner = profile, generation = engineControlGeneration
  let version = engine.chromiumVersion
  let installed = try await refreshInstalledExtensions()
  let items = await ExtensionUpdateCatalog.check(installed, engineVersion: version, unpackedRoot: managedUnpackedDirectory)
  try Task.checkCancellation()
  guard profile == owner, engineControlGeneration == generation, !isTransitioning, !closing else { throw CancellationError() }
  return .init(profile: owner, generation: generation, items: items)
 }

 @discardableResult func startExtensionUpdate(_ id: String, from snapshot: ExtensionUpdateSnapshot) async throws -> ExtensionPackageJob {
  guard snapshot.profile == profile, snapshot.generation == engineControlGeneration,
        let offer = snapshot.items.first(where: { $0.id == id && $0.state == .available }),
        let installed = try await refreshInstalledExtensions().first(where: { $0.id == id && $0.enabled }),
        installed.version == offer.installedVersion, snapshot.profile == profile, snapshot.generation == engineControlGeneration,
        ExtensionUpdateCatalog.supports(installed, unpackedRoot: managedUnpackedDirectory) else {
   throw BrowserFailure(message: "Список расширений изменился. Проверь обновления ещё раз.")
  }
  if extensionPackageJob?.status == .pendingActivation, extensionPackageJob?.extensionID == id {
   throw BrowserFailure(message: "Это обновление уже ожидает активации.")
  }
  return try startExtensionPackage(id)
 }
}
