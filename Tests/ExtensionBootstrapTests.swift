import AppKit
@main struct ExtensionBootstrapTests {
 @MainActor static func main() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-bootstrap-tests-" + UUID().uuidString)
  let suite = "app.taiga.tests." + UUID().uuidString
  setenv("TAIGA_DATA_DIR", root.path, 1); setenv("TAIGA_DEFAULTS_SUITE", suite, 1)
  defer { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let model = BrowserModel(engine: .init(features: .init(browserProtocolControl: true, persistentExtensions: true)))
  let folder = root.appendingPathComponent("sample")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try Data("{\"manifest_version\":3,\"version\":\"1.0\"}".utf8).write(to: folder.appendingPathComponent("manifest.json"))
  model.write([folder.path], "extensions.json")
  let page = model.newTab("https://example.test/first")
  TestEngine.reset(); model.start()
  check(!page.live && TestEngine.creates.map(\.id) == [model.engineControlID], "restored websites wait for the profile extension installation")
  var pending: (String, Int, String, String)?
  TestEngine.protocolCall = { pending = ($0, $1, $2, $3) }
  func respond(_ result: [String: Any]) {
   guard let call = pending else { preconditionFailure("missing protocol call") }; pending = nil
   model.receive(["event": "devtools", "tab": call.0, "generation": model.engineControlGeneration, "id": call.1, "success": true, "payload": String(decoding: try! JSONSerialization.data(withJSONObject: result), as: UTF8.self)])
  }
  model.receive(["event": "created", "tab": model.engineControlID, "generation": model.engineControlGeneration])
  try await Task.sleep(for: .milliseconds(30))
  check(!model.extensionsLoading && pending == nil && !page.live, "browser creation cannot bootstrap before profile preference validation settles")
  model.receive(["event": "control_ready", "tab": model.engineControlID, "generation": "stale-generation"])
  check(!model.extensionsLoading && pending == nil, "an obsolete control-ready event cannot bootstrap the current profile")
  model.receive(["event": "control_ready", "tab": model.engineControlID, "generation": model.engineControlGeneration])
  for _ in 0..<100 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  check(pending?.2 == "Extensions.getExtensions", "bootstrap inspects actual profile installations")
  respond(["extensions": []])
  for _ in 0..<100 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  check(pending?.2 == "Extensions.loadUnpacked", "new public extension code installs once through the profile protocol")
  model.receive(["event": "adopted", "tab": "welcome", "generation": "welcome-1", "profile": "personal", "url": "https://extension.test/welcome", "activate": true])
  check(model.selected == page.id && model.tabs.contains(where: { $0.id == "welcome" }), "installation welcome pages stay available without stealing the restored selection")
  model.switchProfile("work")
  check(model.isTransitioning && model.profile == "personal" && TestEngine.closes.isEmpty, "profile switch waits for an in-flight install without destroying its context")
  respond(["id": "sample"])
  for _ in 0..<100 where TestEngine.closes.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
  check(TestEngine.closes == ["welcome"] && !page.live, "deferred switch closes the control last and never starts a stale website")
  model.receive(["event": "closed", "tab": "welcome", "generation": "welcome-1"])
  check(TestEngine.closes.last == model.engineControlID, "extension control closes after extension-created user tabs")
  let oldID = model.engineControlID, oldGeneration = model.engineControlGeneration
  model.receive(["event": "closed", "tab": oldID, "generation": oldGeneration])
  check(model.profile == "work" && model.engineControlGeneration != oldGeneration && TestEngine.creates.last?.id == model.engineControlID, "next profile creates an isolated control generation")
  model.receive(["event": "control_ready", "tab": oldID, "generation": oldGeneration])
  check(!model.extensionsLoading, "late old-profile control callbacks cannot restart installation")
  check(try await model.refreshInstalledExtensions() == [], "extension catalog is unavailable before the next profile finishes bootstrap")
  let workPage = model.newTab("https://work.example.test/")
  model.receive(["event": "control_ready", "tab": model.engineControlID, "generation": model.engineControlGeneration])
  for _ in 0..<100 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  respond(["extensions": []])
  for _ in 0..<100 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  check(pending?.2 == "Extensions.loadUnpacked", "each new profile independently registers its extension code")
  let installedPath = (try JSONSerialization.jsonObject(with: Data(pending!.3.utf8)) as! [String: Any])["path"] as! String
  check(installedPath != folder.path && FileManager.default.fileExists(atPath: URL(fileURLWithPath: installedPath).appendingPathComponent("manifest.json").path), "Chrome receives a private stable unpacked copy rather than modifying the selected source")
  respond(["id": "sample"])
  for _ in 0..<100 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  check(pending?.2 == "Extensions.getExtensions", "bootstrap refreshes actual installations after loading packages")
  let installed: [[String: Any]] = [["id": "sample", "name": "Sample", "version": "1.0", "path": installedPath, "enabled": true]]
  respond(["extensions": installed])
  for _ in 0..<100 where !model.extensionsReady { try await Task.sleep(for: .milliseconds(5)) }
  check(model.extensionsReady && workPage.live && model.selected == workPage.id, "successful extension startup releases the selected website for navigation")
  model.save()
  let restarted = BrowserModel(engine: model.engine)
  var methods: [String] = []
  TestEngine.protocolCall = { id, number, method, _ in
   methods.append(method)
   let generation = id == restarted.engineControlID ? restarted.engineControlGeneration : restarted.tabs.first(where: { $0.id == id })?.generation ?? ""
   restarted.receive(["event": "devtools", "tab": id, "generation": generation, "id": number, "success": true, "payload": String(decoding: try! JSONSerialization.data(withJSONObject: method == "Extensions.getExtensions" ? ["extensions": installed] : [:]), as: UTF8.self)])
  }
  restarted.start()
  restarted.receive(["event": "control_ready", "tab": restarted.engineControlID, "generation": restarted.engineControlGeneration])
  for _ in 0..<100 where !restarted.extensionsReady { try await Task.sleep(for: .milliseconds(5)) }
  check(restarted.extensionsReady && !methods.contains("Extensions.loadUnpacked"), "a restart with unchanged installed code never reinstalls or repeats onInstalled")
  let target = restarted.current!
  var finished = false, failed = false
  TestEngine.protocolCall = { _, _, _, _ in }
  let request = Task { do { _ = try await restarted.devtools(target.id, "Runtime.evaluate", ["expression": "42"]) } catch { failed = true }; finished = true }
  try await Task.sleep(for: .milliseconds(10))
  restarted.receive(["event": "closed", "tab": target.id, "generation": target.generation])
  try await Task.sleep(for: .milliseconds(10))
  check(finished && failed, "closing a browser rejects its pending protocol operation immediately instead of waiting thirty seconds")
  await request.value
  // A store update moves the registered code out of TAIGA's imported folder.
  // Reloading that older folder would silently downgrade the user's extension.
  try Data("{\"manifest_version\":3,\"version\":\"1.0\",\"key\":\"AQID\"}".utf8).write(to: folder.appendingPathComponent("manifest.json"))
  var loadedVersions: [String] = []
  func boot(_ registry: [[String: Any]]) async throws -> (BrowserModel, [String]) {
   let next = BrowserModel(engine: model.engine)
   var calls: [String] = []
   loadedVersions = []
   TestEngine.protocolCall = { id, number, method, payload in
    calls.append(method)
    if method == "Extensions.loadUnpacked" {
     let arguments = try! JSONSerialization.jsonObject(with: Data(payload.utf8)) as! [String: Any]
     let path = URL(fileURLWithPath: arguments["path"] as! String)
     let manifest = try! JSONSerialization.jsonObject(with: Data(contentsOf: path.appendingPathComponent("manifest.json"))) as! [String: Any]
     loadedVersions.append(manifest["version"] as! String)
    }
    next.receive(["event": "devtools", "tab": id, "generation": next.engineControlGeneration, "id": number, "success": true,
     "payload": String(decoding: try! JSONSerialization.data(withJSONObject: method == "Extensions.getExtensions" ? ["extensions": registry] : ["id": "adjafimgpcmamlejcmfddlakenbeophh"]), as: UTF8.self)])
   }
   next.start(); next.receive(["event": "control_ready", "tab": next.engineControlID, "generation": next.engineControlGeneration])
   for _ in 0..<200 where !next.extensionsReady { try await Task.sleep(for: .milliseconds(5)) }
   check(next.extensionsReady, "extension preservation bootstrap finishes")
   return (next, calls)
  }
  let store: [[String: Any]] = [["id": "adjafimgpcmamlejcmfddlakenbeophh", "name": "Sample", "version": "3.0", "path": root.appendingPathComponent("Chromium/work/Extensions/store/3.0").path, "enabled": true, "unpacked": false]]
  let (_, regularCalls) = try await boot(store)
  check(!regularCalls.contains("Extensions.loadUnpacked"), "a newer store installation is never downgraded by an old imported folder")
  var disabledStore = store; disabledStore[0]["enabled"] = false
  let (_, disabledCalls) = try await boot(disabledStore)
  check(!disabledCalls.contains("Extensions.loadUnpacked"), "a disabled store installation stays disabled across startup")
  let (_, removedCalls) = try await boot([])
  check(!removedCalls.contains("Extensions.loadUnpacked"), "an imported extension removed by the user does not reappear at startup")
  let fresh = root.appendingPathComponent("fresh-copy"), stale = root.appendingPathComponent("older-copy")
  for (path, version) in [(fresh, "1.10"), (stale, "1.9")] {
   try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
   try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "version": version, "key": "AQID", "name": "Duplicate fixture"]).write(to: path.appendingPathComponent("manifest.json"))
  }
  model.write([fresh.path, stale.path], "extensions.json")
  _ = try await boot([])
  check(loadedVersions == ["1.10"], "a stale duplicate after a fresh import cannot shadow its newer extension at startup")
  let newest = root.appendingPathComponent("newer-unregistered-copy")
  try FileManager.default.createDirectory(at: newest, withIntermediateDirectories: true)
  try Data("{\"manifest_version\":3,\"version\":\"2.0\",\"key\":\"AQID\"}".utf8).write(to: newest.appendingPathComponent("manifest.json"))
  model.write([newest.path, fresh.path], "extensions.json")
  _ = try await boot([])
  check(loadedVersions.isEmpty, "a new duplicate path cannot resurrect an extension removed after its earlier registered copy")
  TestEngine.protocolCall = nil
 }
}
