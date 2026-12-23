import Foundation
import CryptoKit

struct ExtensionPackage: Sendable {
 var path: String; var version: String; var fingerprint: String
 var id: String?; var pinned: Bool; var explicit: Bool
 var priorPaths: [String] = []
}

struct InstalledExtensionInfo: Codable, Equatable, Sendable {
 var id: String; var name: String; var version: String; var path: String; var enabled: Bool
 var unpacked: Bool? = nil
 var isUnpacked: Bool { unpacked ?? true }
}
enum ExtensionIdentity {
 static let bundledVideoTranslatorID = "eeeepcodjkbicnbekfopineikgggcglh"
 // Identity matching only. Authenticity is checked by Chromium's CRX verifier.
 static func fromPublicKey(_ key: String) -> String? {
  guard !key.isEmpty, key.utf8.count <= 16_384, let bytes = Data(base64Encoded: key), !bytes.isEmpty else { return nil }
  return SHA256.hash(data: bytes).prefix(16).map { byte in
   String(UnicodeScalar(97 + Int(byte >> 4))!) + String(UnicodeScalar(97 + Int(byte & 15))!)
  }.joined()
 }
}
enum ExtensionCodeStore {
 struct Replacement {
  let fileName: String
  let contents: Data
 }

 static func fingerprint(_ folder: URL, replacing replacement: Replacement? = nil) throws -> String {
  let folder = folder.standardizedFileURL.resolvingSymlinksInPath()
  let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
  guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { throw CocoaError(.fileReadNoSuchFile) }
  var files: [URL] = []
  let metadata = folder.appendingPathComponent("_metadata").path
  for case let file as URL in enumerator {
   if file.standardizedFileURL.resolvingSymlinksInPath().path == metadata { enumerator.skipDescendants(); continue }
   files.append(file)
  }
  files.sort { $0.path < $1.path }
  var digest = SHA256()
  for file in files {
   let values = try file.resourceValues(forKeys: Set(keys))
   guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
   let name = String(file.standardizedFileURL.resolvingSymlinksInPath().path.dropFirst(folder.path.count))
   digest.update(data: Data(name.utf8)); digest.update(data: Data([0]))
   let replacementContents = name == replacement.map({ "/" + $0.fileName }) ? replacement?.contents : nil
   var length = UInt64(replacementContents?.count ?? values.fileSize ?? 0).bigEndian
   withUnsafeBytes(of: &length) { digest.update(data: Data($0)) }
   if let replacementContents { digest.update(data: replacementContents); continue }
   let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
   var read = 0
   while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { digest.update(data: chunk); read += chunk.count }
   guard read == values.fileSize else { throw CocoaError(.fileReadUnknown) }
  }
  return digest.finalize().map { String(format: "%02x", $0) }.joined()
 }
 static func synchronizeBundle(source: URL, destination: URL, replacing replacement: Replacement? = nil) throws {
  let manager = FileManager.default, hash = try fingerprint(source, replacing: replacement)
  let marker = destination.appendingPathComponent(".taiga-source-hash")
  if (try? String(contentsOf: marker, encoding: .utf8)) == hash, (try? fingerprint(destination)) == hash { return }
  try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let staged = destination.deletingLastPathComponent().appendingPathComponent(".extension-" + UUID().uuidString)
  try manager.copyItem(at: source, to: staged)
  defer { try? manager.removeItem(at: staged) }
  // Chrome Web Store verification files are reserved in unpacked packages.
  // Only the new private staging copy is normalized; the source stays intact.
  let metadata = staged.appendingPathComponent("_metadata")
  if manager.fileExists(atPath: metadata.path) { try manager.removeItem(at: metadata) }
  if let replacement {
   try replacement.contents.write(to: staged.appendingPathComponent(replacement.fileName), options: .atomic)
  }
  try Data(hash.utf8).write(to: staged.appendingPathComponent(".taiga-source-hash"), options: .atomic)
  if manager.fileExists(atPath: destination.path) { _ = try manager.replaceItemAt(destination, withItemAt: staged) }
  else { try manager.moveItem(at: staged, to: destination) }
 }
 static func cacheKey(_ source: URL) -> String {
  SHA256.hash(data: Data(source.standardizedFileURL.resolvingSymlinksInPath().path.utf8)).map { String(format: "%02x", $0) }.joined()
 }
 static func preferredPackages(_ packages: [ExtensionPackage]) -> [ExtensionPackage] {
  var selected: [String: Int] = [:]
  var pathsByIdentity: [String: [String]] = [:]
  for (index, package) in packages.enumerated() {
   guard let id = package.id else { continue }
   pathsByIdentity[id, default: []].append(package.path)
   if let previous = selected[id] {
    let current = packages[previous]
    if package.pinned != current.pinned {
     if package.pinned { selected[id] = index }
     continue
    }
    if package.explicit != current.explicit {
     if package.explicit { selected[id] = index }
     continue
    }
    // Equal-priority explicit selections retain the existing last-selection rule.
    if !package.explicit, !package.pinned {
     let incoming = versionComponents(package.version), installed = versionComponents(current.version)
     if let incoming, let installed, incoming.lexicographicallyPrecedes(installed) { continue }
     if incoming == nil && installed != nil { continue }
    }
   }
   selected[id] = index
  }
  return packages.enumerated().compactMap { index, package in
   guard let id = package.id else { return package }
   guard selected[id] == index else { return nil }
   var preferred = package
   preferred.priorPaths = pathsByIdentity[id, default: []].filter { $0 != package.path }
   return preferred
  }
 }
 static func versionComponents(_ version: String) -> [UInt16]? {
  let parts = version.split(separator: ".", omittingEmptySubsequences: false)
  guard (1...4).contains(parts.count) else { return nil }
  let numbers = parts.compactMap { part -> UInt16? in
   guard part.count == 1 || part.first != "0", part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
   return UInt16(part)
  }
  guard numbers.count == parts.count, numbers.contains(where: { $0 != 0 }) else { return nil }
  return numbers + Array(repeating: 0, count: 4 - numbers.count)
 }
 static func needsLoad(path: String, version: String, fingerprint: String, recorded: String?, installed: [InstalledExtensionInfo], id: String? = nil, pinned: Bool = false, explicit: Bool = false) -> Bool {
  if explicit { return true }
  func canonical(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }
  guard let existing = installed.first(where: { (id != nil && $0.id == id) || canonical($0.path) == canonical(path) }) else { return recorded == nil || pinned }
  guard existing.enabled else { return false }
  guard existing.isUnpacked || pinned else { return false }
  if !pinned, id == nil || existing.id == id,
     let incoming = versionComponents(version), let current = versionComponents(existing.version),
     incoming.lexicographicallyPrecedes(current) { return false }
  return canonical(existing.path) != canonical(path) || existing.version != version || fingerprint != recorded
 }
}

enum FDMAutomaticFallback {
 static func worker(in folder: URL) throws -> ExtensionCodeStore.Replacement? {
  let name = "worker.js"
  let file = folder.appendingPathComponent(name)
  guard file.resolvingSymlinksInPath().path == file.path,
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        values.isRegularFile == true, values.fileSize == 7_888 else { return nil }
  let data = try Data(contentsOf: file)
  let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  guard hash == "0430e4f037f1169b9dd21c1ae36c0dd039f96c40596fd500b8923f8db8ecba57",
        var source = String(data: data, encoding: .utf8) else { return nil }

  // The stock worker treats a native timeout as a successful handoff and
  // leaves the original download paused on failure. Adapt this exact version
  // in the private cache while preserving the explicit send-to-FDM action.
  let replacements = [
   ("const execute = async d =>", "const execute = async (d, automatic = false) =>"),
   ("if (!prefs.executable) {", """
   if (!prefs.executable) {
       if (automatic) throw Error(chrome.i18n.getMessage('bg_empty'));
   """),
   ("new Promise(resolve => setTimeout(() => { // resolve with delay", """
   new Promise((resolve, reject) => setTimeout(() => {
         if (automatic) return reject(Error('Free Download Manager не ответил'));
   """),
   ("}, config.delay || 5000))", "}, automatic ? 12000 : (config.delay || 5000)))"),
   ("if (!res) {", """
   if (!res) {
       if (automatic) throw Error('Free Download Manager недоступен');
   """),
   ("""
     chrome.storage.local.get({
       resumed: false,
   """, """
     chrome.storage.local.get({
       enabled: false,
       resumed: false,
   """),
   ("""
     }, prefs => {
       if (prefs.resumed === false) {
   """, """
     }, prefs => {
       if (!prefs.enabled) return;
       if (prefs.resumed === false) {
   """),
   ("""
     if (enabled) {
       chrome.downloads.onCreated.addListener(observe);
     }
     else {
       chrome.downloads.onCreated.removeListener(observe);
     }
   """, """
     // MV3 wakes do not dispatch onStartup/onInstalled. The listener is always
     // registered synchronously; observe checks the saved switch before acting.
   """),
   ("chrome.action.onClicked.addListener(onCommand);", """
   chrome.downloads.onCreated.addListener(observe);
   chrome.action.onClicked.addListener(onCommand);
   void onCommand(false);
   """),
   ("""
         chrome.downloads.pause(d.id, () => chrome.tabs.query({
           active: true,
           currentWindow: true
         }, tabs => {
           transfer(d, tabs && tabs.length ? tabs[0] : {});
         }));
   """, "      void taigaAutomaticTransfer(d);"),
   ("let id;\nfunction observe", """
   async function taigaAutomaticTransfer(download) {
     try {
       // An empty partial file cannot survive a restart. A download that
       // finishes locally before this checkpoint has no need for a handoff.
       let ready = false;
       for (let attempt = 0; attempt < 30; attempt++) {
         const [current] = await chrome.downloads.search({id: download.id});
         if (!current || current.state !== 'in_progress' || current.paused) return;
         ready = current.bytesReceived > 0 && Boolean(current.filename);
         if (ready) break;
         await new Promise(resolve => setTimeout(resolve, 50));
       }
       if (!ready) return;
       await chrome.downloads.pause(download.id);
     } catch {
       return;
     }
     // Acceptance is not a completion result. Keep the original available in
     // TAIGA while FDM owns its separate task.
     try {
       await execute(download, true);
     } catch (error) {
       try {
         await chrome.downloads.resume(download.id);
       } catch (resumeError) {
         console.warn(resumeError);
       }
       notify(error);
     }
   }

   let id;
   function observe
   """)
  ]
  for (original, updated) in replacements {
   guard let range = source.range(of: original) else { throw CocoaError(.fileReadCorruptFile) }
   source.replaceSubrange(range, with: updated)
  }
  return .init(fileName: name, contents: Data(source.utf8))
 }
}

enum ProfileExtensionImport {
 struct Result: Sendable {
  var sources: [String]
  var changed = 0, unchanged = 0, failed = 0
 }

 static func stage(profile: URL, destination: URL, sources: [String]) throws -> Result {
  let manager = FileManager.default
  let data = try Data(contentsOf: profile.appendingPathComponent("Secure Preferences"))
  guard let preferences = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let extensions = preferences["extensions"] as? [String: Any],
        let settings = extensions["settings"] as? [String: [String: Any]]
  else { throw CocoaError(.fileReadCorruptFile) }
  let sourceRoot = profile.appendingPathComponent("Extensions").standardizedFileURL.resolvingSymlinksInPath()
  var result = Result(sources: sources)
  for id in settings.keys.sorted() {
   guard id.utf8.count == 32, id.utf8.allSatisfy({ (97...112).contains($0) }),
         id != ExtensionIdentity.bundledVideoTranslatorID, let info = settings[id],
         info["state"] == nil || info["state"] as? Int == 1,
         info["disable_reasons"] == nil || (info["disable_reasons"] as? [Int])?.isEmpty == true || info["disable_reasons"] as? Int == 0,
         manager.fileExists(atPath: sourceRoot.appendingPathComponent(id).path)
   else { continue }
   let target = destination.appendingPathComponent(id)
   do {
    guard let path = info["path"] as? String else { throw CocoaError(.fileReadCorruptFile) }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0] == id, !parts[1].isEmpty, parts[1] != ".", parts[1] != ".." else {
     throw CocoaError(.fileReadCorruptFile)
    }
    let source = sourceRoot.appendingPathComponent(path)
    guard source.resolvingSymlinksInPath().path == source.path else { throw CocoaError(.fileReadCorruptFile) }
    let manifest = try readManifest(source)
    guard manifest["manifest_version"] as? Int == 3 else { continue }
    let stored = info["manifest"] as? [String: Any]
    guard let version = manifest["version"] as? String, let components = ExtensionCodeStore.versionComponents(version),
          stored?["version"] == nil || stored?["version"] as? String == version,
          let key = (manifest["key"] ?? stored?["key"]) as? String, ExtensionIdentity.fromPublicKey(key) == id
    else { throw CocoaError(.fileReadCorruptFile) }
    let changed = try replacePackage(source: source, target: target, id: id, key: key, version: version, components: components)
    if changed || !result.sources.contains(target.path) { result.changed += 1 }
    else { result.unchanged += 1 }
    if !result.sources.contains(target.path) { result.sources.append(target.path) }
   } catch { result.failed += 1 }
  }
  return result
 }

 private static func readManifest(_ folder: URL) throws -> [String: Any] {
  let file = folder.appendingPathComponent("manifest.json")
  guard file.resolvingSymlinksInPath().path == file.path,
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
  else { throw CocoaError(.fileReadCorruptFile) }
  return manifest
 }

 private static func replacePackage(source: URL, target: URL, id: String, key: String, version: String, components: [UInt16]) throws -> Bool {
  let manager = FileManager.default
  guard target.standardizedFileURL.resolvingSymlinksInPath().path == target.standardizedFileURL.path else {
   throw CocoaError(.fileWriteInvalidFileName)
  }
  let existing = try? readManifest(target)
  let current = (existing?["key"] as? String).flatMap(ExtensionIdentity.fromPublicKey) == id
   ? (existing?["version"] as? String).flatMap(ExtensionCodeStore.versionComponents) : nil
  if let current, components.lexicographicallyPrecedes(current) { return false }
  let staged = target.deletingLastPathComponent().appendingPathComponent(".extension-import-" + UUID().uuidString)
  defer { try? manager.removeItem(at: staged) }
  try ExtensionCodeStore.synchronizeBundle(source: source, destination: staged)
  let originalHash = try String(contentsOf: staged.appendingPathComponent(".taiga-source-hash"), encoding: .utf8)
  guard try ExtensionCodeStore.fingerprint(staged) == originalHash,
        let entries = manager.enumerator(at: staged, includingPropertiesForKeys: [.isSymbolicLinkKey])
  else { throw CocoaError(.fileReadCorruptFile) }
  for case let file as URL in entries {
   if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { throw CocoaError(.fileReadCorruptFile) }
  }
  var manifest = try readManifest(staged)
  guard manifest["manifest_version"] as? Int == 3, manifest["version"] as? String == version,
        manifest["key"] == nil || (manifest["key"] as? String).flatMap(ExtensionIdentity.fromPublicKey) == id
  else { throw CocoaError(.fileReadCorruptFile) }
  if manifest["key"] == nil {
   manifest["key"] = key
   try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: staged.appendingPathComponent("manifest.json"), options: .atomic)
  }
  if current == components, try ExtensionCodeStore.fingerprint(staged) == ExtensionCodeStore.fingerprint(target) { return false }
  if manager.fileExists(atPath: target.path) { _ = try manager.replaceItemAt(target, withItemAt: staged) }
  else { try manager.moveItem(at: staged, to: target) }
  return true
 }
}
