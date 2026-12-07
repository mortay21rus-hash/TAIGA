import AppKit
@main struct ExtensionPackageInstallTests {
 @MainActor static func main() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-package-model-" + UUID().uuidString)
  let suite = "app.taiga.package-tests." + UUID().uuidString
  setenv("TAIGA_DATA_DIR", root.path, 1); setenv("TAIGA_DEFAULTS_SUITE", suite, 1)
  defer { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite); TestEngine.protocolCall = nil }
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let id = "pejdijmoenmkgeppbflobdenhhabjlaj"
  let version = "156.0.8078.88"
  let features = EngineFeatures(browserProtocolControl: true, persistentExtensions: true, verifiedPackageInstalls: true)
  let loader: ExtensionPackageLoader = { request, folder in
   precondition(request.chromiumVersion == version)
   let writer = try ExtensionPackageWriter(id: request.id, root: folder); try writer.append(Data("Cr24abcdefghijkl".utf8)); return try writer.finish()
  }
  func make(_ download: @escaping ExtensionPackageLoader = loader) -> BrowserModel {
   var engine = EngineCapabilities(features: features)
   engine.chromiumVersion = version
   let model = BrowserModel(engine: engine, packageLoader: download)
   model.engineControlLive = true; model.extensionsReady = true; return model
  }
  let model = make(); let originalSession = model.persistedSession
  var pending: (String, Int, String)?
  var packagePath = "", calls = [String]()
  TestEngine.protocolCall = { target, number, method, parameters in
   calls.append(method)
   let generation = model.tabs.first { $0.id == target }?.generation ?? model.engineControlGeneration
   if method == "Extensions.installPackage" {
    let fields = try! JSONSerialization.jsonObject(with: Data(parameters.utf8)) as! [String: String]
    packagePath = fields["path"]!; check(fields["id"] == id && fields["sha256"] == "5dacf30b287b7f3ec6e87759dad081ddaf0bfdea8a17f71684c69b98be2a65ad", "engine installation receives the exact downloaded identity and hash")
    pending = (target, number, generation); return
   }
   let payload = method == "Target.getTargetInfo" ? "{\"targetInfo\":{\"url\":\"\(model.current!.url)\"}}" : "{}"
   model.receive(["event": "devtools", "tab": target, "generation": generation, "id": number, "success": true, "payload": payload])
  }
  let job = try model.startExtensionPackage(id)
  for _ in 0..<200 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  check(job.profile == "personal" && model.extensionPackageBusy && pending != nil, "package installation starts an opaque job in the owning profile")
  check(pending?.0 == model.selected && model.current?.url.hasPrefix("data:text/html;") == true &&
        pending?.0 != model.engineControlID, "the native permission prompt uses a local approval page")
  check(model.persistedSession == originalSession && model.address.isEmpty,
        "the temporary approval page stays out of the saved session and address field")
  check(FileManager.default.fileExists(atPath: packagePath), "the package stays available while Chromium is verifying or prompting")
  model.switchProfile("work")
  check(model.profile == "personal" && model.isTransitioning && TestEngine.closes.isEmpty, "a permission prompt retains its owning profile until completion")
  let call = pending!; pending = nil
  model.receive(["event": "devtools", "tab": call.0, "generation": call.2, "id": call.1, "success": true, "payload": "{\"id\":\"\(id)\",\"version\":\"3.4.0\"}"])
  for _ in 0..<200 where model.extensionPackageBusy { try await Task.sleep(for: .milliseconds(5)) }
  check(model.extensionPackageJob?.status == .succeeded && model.extensionPackageJob?.version == "3.4.0", "only a matching real installation receipt reports success")
  let startup: [String] = model.read("extensions.json") ?? []
  check(!FileManager.default.fileExists(atPath: packagePath) && !startup.contains(packagePath), "store staging is cleaned without adding it to global unpacked startup paths")
  check(!TestEngine.closes.isEmpty, "a deferred profile transition resumes after the installation receipt")
  let cancelled = make { _, _ in try await Task.sleep(for: .seconds(60)); throw CancellationError() }
  TestEngine.reset(); TestEngine.protocolCall = nil
  _ = try cancelled.startExtensionPackage(id); cancelled.cancelExtensionPackage()
  for _ in 0..<200 where cancelled.extensionPackageBusy { try await Task.sleep(for: .milliseconds(5)) }
  check(cancelled.extensionPackageJob?.status == .cancelled && TestEngine.creates.isEmpty, "cancellation during download never opens or dispatches an installer")
  let unsupported = BrowserModel()
  do { _ = try unsupported.startExtensionPackage(id); preconditionFailure("old engine accepted package") } catch { print("PASS an older engine cannot silently fall back to unpacked installation") }
  let legacy = try JSONDecoder().decode(EngineFeatures.self, from: Data("{}".utf8))
  check(!legacy.verifiedPackageInstalls, "older engine manifests do not advertise package verification")
  func terminal(_ reply: String?, closed: Bool = false) async throws -> (BrowserModel, String) {
   let next = make(); var path = ""
   TestEngine.protocolCall = { target, number, method, parameters in
    let generation = next.tabs.first { $0.id == target }?.generation ?? next.engineControlGeneration
    if method == "Extensions.installPackage" {
     path = (try! JSONSerialization.jsonObject(with: Data(parameters.utf8)) as! [String: String])["path"]!
     if closed { next.receive(["event": "closed", "tab": target, "generation": generation]) }
     else { next.receive(["event": "devtools", "tab": target, "generation": generation, "id": number, "success": reply != nil, "payload": reply ?? "{\"message\":\"User cancelled native permission prompt\"}"]) }
    } else {
     next.receive(["event": "devtools", "tab": target, "generation": generation, "id": number, "success": true, "payload": method == "Target.getTargetInfo" ? "{\"targetInfo\":{\"url\":\"\(next.current!.url)\"}}" : "{}"])
    }
   }
   _ = try next.startExtensionPackage(id)
   for _ in 0..<200 where next.extensionPackageBusy { try await Task.sleep(for: .milliseconds(5)) }
   check(!next.extensionPackageBusy && !path.isEmpty, "installation terminal outcome releases its profile operation")
   return (next, path)
  }
  let (declined, declinedPath) = try await terminal(nil)
  check(declined.extensionPackageJob?.status == .failed && !FileManager.default.fileExists(atPath: declinedPath), "native permission refusal never reports success and releases completed staging")
  let finishedApproval = declined.current!
  check(TestEngine.closes.last == finishedApproval.id, "a settled refusal closes the temporary approval page")
  declined.browserClosed(finishedApproval.instance)
  check(declined.selected == finishedApproval.openerID && !declined.tabs.contains { $0.id == finishedApproval.id },
        "closing the approval page returns to the previously selected tab")
  let (mismatched, uncertainPath) = try await terminal("{\"id\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"version\":\"1\"}")
  check(mismatched.extensionPackageJob?.status == .uncertain && FileManager.default.fileExists(atPath: uncertainPath), "a mismatched receipt cannot claim success or remove possibly active installer input")
  let (staged, stagedPath) = try await terminal("{\"id\":\"\(id)\",\"version\":\"3.4.1\",\"pendingActivation\":true}")
  check(staged.extensionPackageJob?.status.rawValue == "pending_activation" &&
        staged.extensionPackageJob?.version == "3.4.1" && !FileManager.default.fileExists(atPath: stagedPath),
        "a verified staged update reports pending activation and releases the downloaded package")
  let (malformed, malformedPath) = try await terminal("{\"id\":\"\(id)\",\"version\":\"3.4.1\",\"pendingActivation\":1}")
  check(malformed.extensionPackageJob?.status == .uncertain && FileManager.default.fileExists(atPath: malformedPath),
        "a malformed activation flag cannot claim installation or staging")
  let (disconnected, disconnectedPath) = try await terminal(nil, closed: true)
  check(disconnected.extensionPackageJob?.status == .uncertain && FileManager.default.fileExists(atPath: disconnectedPath), "destroying a prompting target reports uncertainty rather than claiming rollback")
  let failedDownload = make { _, _ in throw ExtensionPackageFailure.response }
  TestEngine.reset(); TestEngine.protocolCall = nil
  _ = try failedDownload.startExtensionPackage(id)
  for _ in 0..<200 where failedDownload.extensionPackageBusy { try await Task.sleep(for: .milliseconds(5)) }
  check(failedDownload.extensionPackageJob?.status == .failed && TestEngine.creates.isEmpty, "failed download cannot dispatch an installer or change registered extensions")
  let folder = root.appendingPathComponent("not-ready-source")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try Data("{\"manifest_version\":3,\"version\":\"1\"}".utf8).write(to: folder.appendingPathComponent("manifest.json"))
  let loading = make(); loading.extensionsReady = false
  await loading.installExtension(folder)
  let paths: [String] = loading.read("extensions.json") ?? []
  check(!paths.contains(folder.path), "explicit unpacked replacement waits for a ready profile instead of silently queuing a different startup action")
  let commandModel = make { _, _ in try await Task.sleep(for: .seconds(60)); throw CancellationError() }
  let started = try commandModel.extensionPackageCommand(["operation": "install", "source": id]) as! [String: Any]
  check(started["profile"] as? String == "personal" && started["status"] as? String == "downloading", "MCP installation returns immediately with a profile-bound opaque receipt")
  for operation in ["install_status", "cancel_install"] {
   do { _ = try commandModel.extensionPackageCommand(["operation": operation, "jobID": "wrong"]); preconditionFailure("wrong job accepted") }
   catch { print("PASS \(operation) refuses a different installation job") }
  }
  do { _ = try commandModel.extensionPackageCommand(["operation": "cancel_install"]); preconditionFailure("implicit cancel accepted") }
  catch { print("PASS MCP cancellation requires the exact current installation ID") }
  _ = try commandModel.extensionPackageCommand(["operation": "cancel_install", "jobID": started["id"]!])
  for _ in 0..<200 where commandModel.extensionPackageBusy { try await Task.sleep(for: .milliseconds(5)) }
  let terminal = try commandModel.extensionPackageCommand(["operation": "install_status", "jobID": started["id"]!]) as! [String: Any]
  check((terminal["job"] as? [String: Any])?["status"] as? String == "cancelled", "polling the same MCP receipt reports completed pre-dispatch cancellation")
  let stalled = make(); var installerDispatched = false
  TestEngine.protocolCall = { target, number, method, _ in
   if method == "Target.getTargetInfo" { return }
   if method == "Extensions.installPackage" { installerDispatched = true; return }
   let generation = stalled.tabs.first { $0.id == target }?.generation ?? stalled.engineControlGeneration
   stalled.receive(["event": "devtools", "tab": target, "generation": generation, "id": number, "success": true, "payload": "{}"])
  }
  _ = try stalled.startExtensionPackage(id)
  for _ in 0..<80 where stalled.extensionPackageBusy { try await Task.sleep(for: .milliseconds(100)) }
  check(!stalled.extensionPackageBusy && stalled.extensionPackageJob?.status == .failed && !installerDispatched, "an unresponsive manager has a bounded readiness deadline and never dispatches installation")
  let bundledURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/VOT/manifest.json")
  var pinnedManifest = try JSONSerialization.jsonObject(with: Data(contentsOf: bundledURL)) as! [String: Any]
  pinnedManifest["version"] = "0.0.1"
  let pinnedFolder = root.appendingPathComponent("pinned-source")
  try FileManager.default.createDirectory(at: pinnedFolder, withIntermediateDirectories: true)
  try JSONSerialization.data(withJSONObject: pinnedManifest).write(to: pinnedFolder.appendingPathComponent("manifest.json"))
  let pinned = BrowserModel(); await pinned.installExtension(pinnedFolder)
  let pinnedPaths: [String] = pinned.read("extensions.json") ?? []
  check(!pinnedPaths.contains(pinnedFolder.path), "an explicit folder cannot silently replace or pretend to replace TAIGA's pinned video translator")
  let credentials = make()
  TestEngine.protocolCall = { target, number, method, _ in
   precondition(method == "Extensions.getExtensions")
   let catalog = ["extensions": [["id": id, "name": "iCloud Passwords", "version": "3.4.0",
                                 "path": "/tmp/unpacked", "enabled": true, "unpacked": true]]]
   let payload = String(decoding: try! JSONSerialization.data(withJSONObject: catalog), as: UTF8.self)
   credentials.receive(["event": "devtools", "tab": target, "generation": credentials.engineControlGeneration,
                        "id": number, "success": true, "payload": payload])
  }
  var refusedUnpacked = false
  do { try await credentials.connectApplePasswords() } catch { refusedUnpacked = true }
  let host = root.appendingPathComponent("Chromium/NativeMessagingHosts/com.apple.passwordmanager.json")
  check(refusedUnpacked && !FileManager.default.fileExists(atPath: host.path),
        "an unpacked extension with Apple's public ID cannot enable the password host")
 }
}
