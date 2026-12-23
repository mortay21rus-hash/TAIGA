import Foundation
@main struct ExtensionStoreTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-extension-tests-" + UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let source = root.appendingPathComponent("source"), cache = root.appendingPathComponent("cache")
  try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
  try Data("{\"version\":\"1.0\"}".utf8).write(to: source.appendingPathComponent("manifest.json"))
  try Data("first".utf8).write(to: source.appendingPathComponent("background.js"))
  let first = try ExtensionCodeStore.fingerprint(source)
  try ExtensionCodeStore.synchronizeBundle(source: source, destination: cache)
  check(try ExtensionCodeStore.fingerprint(cache) == first, "bundled extension cache preserves the signed bundle's exact code")
  try Data("second".utf8).write(to: source.appendingPathComponent("background.js"))
  let second = try ExtensionCodeStore.fingerprint(source)
  check(second != first, "changing extension code invalidates its fingerprint without relying on version text")
  try ExtensionCodeStore.synchronizeBundle(source: source, destination: cache)
  check(try ExtensionCodeStore.fingerprint(cache) == second, "bundled extension update replaces code at a stable path")
  let metadata = source.appendingPathComponent("_metadata")
  try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
  try Data("store verification metadata".utf8).write(to: metadata.appendingPathComponent("verified_contents.json"))
  check(try ExtensionCodeStore.fingerprint(source) == second, "store verification metadata is excluded from unpacked code identity")
  let unpacked = root.appendingPathComponent("unpacked")
  try ExtensionCodeStore.synchronizeBundle(source: source, destination: unpacked)
  check(!FileManager.default.fileExists(atPath: unpacked.appendingPathComponent("_metadata").path) && FileManager.default.fileExists(atPath: metadata.path), "unpacked staging omits reserved metadata without modifying the source")
  check(try ExtensionCodeStore.fingerprint(unpacked) == second, "unpacked staging preserves all extension code and its public manifest identity")
  let replacement = ExtensionCodeStore.Replacement(fileName: "background.js", contents: Data("adapted".utf8))
  try ExtensionCodeStore.synchronizeBundle(source: source, destination: unpacked, replacing: replacement)
  let adapted = try ExtensionCodeStore.fingerprint(source, replacing: replacement)
  check(try ExtensionCodeStore.fingerprint(unpacked) == adapted && adapted != second, "staging records the fingerprint of the adapted code")
  check(try ExtensionCodeStore.fingerprint(source) == second, "adapted code leaves the extension source intact")
  try ExtensionCodeStore.synchronizeBundle(source: source, destination: unpacked)
  check(try ExtensionCodeStore.fingerprint(unpacked) == second, "removing an adaptation restores the original code at the same path")
  let item = InstalledExtensionInfo(id: "sample", name: "Sample", version: "1.0", path: cache.path, enabled: true)
  check(!ExtensionCodeStore.needsLoad(path: cache.path, version: "1.0", fingerprint: second, recorded: second, installed: [item]), "unchanged persistent installation is not reinstalled at startup")
  check(ExtensionCodeStore.needsLoad(path: cache.path, version: "1.0", fingerprint: second, recorded: first, installed: [item]), "a changed code package requests one reload")
  var disabled = item; disabled.enabled = false
  check(!ExtensionCodeStore.needsLoad(path: cache.path, version: "2.0", fingerprint: second, recorded: first, installed: [disabled]), "an extension disabled by the user is not silently re-enabled")
  check(ExtensionIdentity.fromPublicKey("AQID") == "adjafimgpcmamlejcmfddlakenbeophh", "public manifest identity uses Chromium's SHA256 nibble mapping")
  check(ExtensionIdentity.fromPublicKey("") == nil && ExtensionIdentity.fromPublicKey("not a key") == nil, "missing or malformed public keys never invent an identity")
  let legacy = try JSONDecoder().decode(InstalledExtensionInfo.self, from: Data("{\"id\":\"sample\",\"name\":\"Sample\",\"version\":\"1\",\"path\":\"/tmp/source\",\"enabled\":true}".utf8))
  check(legacy.isUnpacked, "older registry replies retain unpacked compatibility")
  check(!ExtensionCodeStore.needsLoad(path: cache.path, version: "2", fingerprint: second, recorded: first, installed: []), "startup respects removal of previously registered imported code")
  check(ExtensionCodeStore.needsLoad(path: cache.path, version: "2", fingerprint: second, recorded: first, installed: [], pinned: true), "bundled pinned code can recover a missing installation")
  check(ExtensionCodeStore.needsLoad(path: cache.path, version: "2", fingerprint: second, recorded: first, installed: [disabled], explicit: true), "explicit user installation can replace a previously disabled unpacked extension")
  let newer = InstalledExtensionInfo(id: "sample", name: "Sample", version: "1.10", path: root.appendingPathComponent("newer").path, enabled: true)
  check(!ExtensionCodeStore.needsLoad(path: cache.path, version: "1.9.99", fingerprint: second, recorded: first, installed: [newer], id: "sample"), "automatic startup cannot downgrade a newer unpacked extension from a stale registry path")
  check(ExtensionCodeStore.needsLoad(path: cache.path, version: "1.9.99", fingerprint: second, recorded: first, installed: [newer], id: "sample", explicit: true), "an explicit selection can still replace newer unpacked code")
  check(ExtensionCodeStore.needsLoad(path: cache.path, version: "1.9.99", fingerprint: second, recorded: first, installed: [newer], id: "sample", pinned: true), "browser-pinned integration code keeps its own version policy")
  let oldPackage = ExtensionPackage(path: "/old", version: "1.9", fingerprint: first, id: "sample", pinned: false, explicit: false)
  let newPackage = ExtensionPackage(path: "/new", version: "1.10", fingerprint: second, id: "sample", pinned: false, explicit: false)
  let chosen = ExtensionCodeStore.preferredPackages([newPackage, oldPackage])
  check(chosen.map(\.path) == ["/new"] && chosen[0].priorPaths == ["/old"], "numeric version selection retains the other paths for removal protection")
  var explicitOld = oldPackage; explicitOld.explicit = true
  check(ExtensionCodeStore.preferredPackages([explicitOld, newPackage]).map(\.path) == ["/old"], "an explicit selection wins over a newer automatic registry entry")
  var pinned = oldPackage; pinned.pinned = true
  check(ExtensionCodeStore.preferredPackages([pinned, explicitOld, newPackage]).map(\.path) == ["/old"], "bundled pinned code wins over external explicit and automatic copies")
  var later = newPackage; later.path = "/later"
  check(ExtensionCodeStore.preferredPackages([newPackage, later]).map(\.path) == ["/later"], "equal versions retain the last registered path")
  var anonymous = newPackage; anonymous.id = nil
  var anonymousOther = oldPackage; anonymousOther.id = nil
  check(ExtensionCodeStore.preferredPackages([anonymous, anonymousOther]).map(\.path) == ["/new", "/old"], "packages without a stable public identity remain independent")

  let sourceProfile = root.appendingPathComponent("source profile"), imported = root.appendingPathComponent("Extensions")
  let extensionID = "adjafimgpcmamlejcmfddlakenbeophh", publicKey = "AQID"
  let target = imported.appendingPathComponent(extensionID)
  func makePackage(id: String, version: String, contents: String, manifestVersion: Int = 3, key: String? = nil) throws -> URL {
   let package = sourceProfile.appendingPathComponent("Extensions/\(id)/\(version)_0")
   try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
   var manifest: [String: Any] = ["manifest_version": manifestVersion, "version": version, "name": "Example"]
   manifest["key"] = key
   try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys).write(to: package.appendingPathComponent("manifest.json"))
   try Data(contents.utf8).write(to: package.appendingPathComponent("background.js"))
   return package
  }
  func state(id: String = extensionID, version: String, reasons: [Int] = [], path: String? = nil, key: String = publicKey) -> [String: Any] {
   ["path": path ?? "\(id)/\(version)_0", "manifest": ["key": key, "version": version], "disable_reasons": reasons]
  }
  func preferences(_ settings: [String: Any]) throws {
   try JSONSerialization.data(withJSONObject: ["extensions": ["settings": settings]]).write(to: sourceProfile.appendingPathComponent("Secure Preferences"))
  }
  func readManifest(_ folder: URL) throws -> [String: Any] {
   try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as! [String: Any]
  }
  func contents(_ folder: URL) throws -> String { try String(contentsOf: folder.appendingPathComponent("background.js"), encoding: .utf8) }
  _ = try makePackage(id: extensionID, version: "1.9", contents: "old code")
  let active = try makePackage(id: extensionID, version: "1.10", contents: "current code")
  _ = try makePackage(id: extensionID, version: "2.0", contents: "unreferenced folder")
  try preferences([extensionID: state(version: "1.9")])
  let initial = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: [source.path])
  check(try initial.changed == 1 && initial.sources == [source.path, target.path] && (readManifest(target))["version"] as? String == "1.9", "first import selects the registered version and preserves other source paths")
  try preferences([extensionID: state(version: "1.10")])
  let updated = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: initial.sources)
  let targetManifest = try readManifest(target)
  check(try updated.changed == 1 && updated.sources == initial.sources && targetManifest["version"] as? String == "1.10" && (contents(target)) == "current code", "repeat import updates the manifest and code together using the active version")
  check(try targetManifest["key"] as? String == publicKey && (readManifest(active))["key"] == nil, "identity is restored only in the staged copy")
  let unchanged = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: updated.sources)
  check(unchanged.changed == 0 && unchanged.unchanged == 1 && unchanged.failed == 0, "same package re-import is idempotent")
  try preferences([extensionID: state(version: "1.9")])
  let older = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: updated.sources)
  check(try older.unchanged == 1 && (contents(target)) == "current code", "an older active source cannot downgrade the imported package")
  try preferences([extensionID: state(version: "2.0", reasons: [1])])
  let disabledImport = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: updated.sources)
  check(try disabledImport.changed == 0 && disabledImport.failed == 0 && (contents(target)) == "current code", "disabled source profile extensions are skipped")
  _ = try makePackage(id: extensionID, version: "3.0", contents: "legacy code", manifestVersion: 2)
  try preferences([extensionID: state(version: "3.0")])
  let legacyImport = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: updated.sources)
  check(try legacyImport.changed == 0 && legacyImport.failed == 0 && (contents(target)) == "current code", "Manifest V2 packages are skipped")
  try preferences([extensionID: state(version: "2.0", path: "\(extensionID)/../\(extensionID)/2.0_0")])
  let traversal = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: updated.sources)
  check(try traversal.failed == 1 && (contents(target)) == "current code", "an invalid active path cannot replace an imported package")
  try preferences([extensionID: state(version: "2.0", key: "BAUG")])
  let wrongIdentity = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: updated.sources)
  check(try wrongIdentity.failed == 1 && (contents(target)) == "current code", "an identity mismatch preserves the previously imported code")
  let unsafe = try makePackage(id: extensionID, version: "4.0", contents: "unsafe code")
  try FileManager.default.createSymbolicLink(at: unsafe.appendingPathComponent("linked.js"), withDestinationURL: source.appendingPathComponent("background.js"))
  try preferences([extensionID: state(version: "4.0")])
  let unsafeImport = try ProfileExtensionImport.stage(profile: sourceProfile, destination: imported, sources: updated.sources)
  check(try unsafeImport.failed == 1 && (contents(target)) == "current code", "a rejected staging copy leaves the prior package intact")
 }
}
