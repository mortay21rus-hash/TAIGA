import AppKit
import SQLite3

@main struct SessionMigrationTests {
 private static func createFavicons(_ file: URL) {
  var database: OpaquePointer?
  precondition(sqlite3_open(file.path, &database) == SQLITE_OK)
  defer { sqlite3_close(database) }
  let png = "89504e470d0a1a0a0000000d4948445200000020000000200802000000fc18eda30000002849444154789cedcd310d00000803b089c3bf25a68283a449ff26b3b7040281402010080402c197a09aea0c4c833b257a0000000049454e44ae426082"
  let schema = """
   CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY, page_url TEXT NOT NULL, icon_id INTEGER);
   CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL,
    last_updated INTEGER, image_data BLOB, width INTEGER, height INTEGER);
   INSERT INTO icon_mapping VALUES (1, 'https://example.test/', 1), (2, 'https://newest.test/other', 2);
   INSERT INTO favicon_bitmaps VALUES (1, 1, 1, X'\(png)', 32, 32), (2, 1, 2, X'00', 32, 32),
    (3, 2, 1, X'\(png)', 32, 32);
   """
  precondition(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)
 }
 private static func rejectsNonregularSource(_ source: URL) throws -> Bool {
  let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--reject-nonregular", source.path]
  let finished = DispatchSemaphore(value: 0); child.terminationHandler = { _ in finished.signal() }; try child.run()
  let exited = finished.wait(timeout: .now() + 3) == .success
  if !exited { child.terminate(); child.waitUntilExit() }
  return exited && child.terminationStatus == 0
 }
 @MainActor static func main() async throws {
  if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--reject-nonregular" {
   do { _ = try SessionImportStore.readImport(URL(fileURLWithPath: CommandLine.arguments[2])); exit(2) }
   catch { exit(0) }
  }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-session-migration-" + UUID().uuidString)
  let suite = "app.taiga.session-migration." + UUID().uuidString
  setenv("TAIGA_DATA_DIR", root.path, 1); setenv("TAIGA_DEFAULTS_SUITE", suite, 1)
  defer { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  func check(_ ok: Bool, _ name: String) { precondition(ok, name); print("PASS \(name)") }
  let source = root.appendingPathComponent("Session_100")
  let faviconCache = root.appendingPathComponent("Favicons")
  createFavicons(faviconCache)
  let sourceIconBytes = try Data(contentsOf: faviconCache)
  let fixture = SessionImportFixture.file(SessionImportFixture.window(10) + SessionImportFixture.tab(11) + SessionImportFixture.tab(12, index: 1) + SessionImportFixture.command(12, SessionImportFixture.int(11) + Data([1, 0, 0, 0])))
  try fixture.write(to: source)
  let model = BrowserModel(), original = model.tabs.map(\.saved), selected = model.selected
  TestEngine.reset()
  let preview = try await model.previewSessionImport(source)
  check(preview.addedTabs == 2 && preview.alreadyPresent == 0, "session preview reports new tabs before changing the destination")
  check(model.tabs.map(\.saved) == original && model.selected == selected, "session preview preserves existing tabs and selection")
  check(try Data(contentsOf: source) == fixture, "session preview leaves its source file unchanged")
  check(try model.commitSessionImport(preview) == 2, "confirmed session import adds its actual tabs")
  check(Array(model.tabs.prefix(original.count)).map(\.saved) == original && model.selected == selected, "session import preserves all existing tabs and the active page")
  check(model.tabs.suffix(2).allSatisfy { !$0.live } && TestEngine.creates.isEmpty, "imported pages remain unloaded and create no Chromium views")
  check(model.tabs.suffix(2).allSatisfy { $0.favicon != nil && $0.faviconData != nil }, "imported tabs display their cached icon even with a newer corrupt bitmap")
  check(try Data(contentsOf: faviconCache) == sourceIconBytes, "reading mapped favicons leaves the source cache unchanged")
  check(model.tabs.suffix(2).filter(\.pinned).count == 1, "model import preserves source pinning")
  check(model.tabs.suffix(2).map(\.url) == ["https://example.test/", "https://example.test/"], "model import keeps duplicate URLs belonging to different source tabs")
  let target = root.appendingPathComponent("session-personal.json")
  let saved = try JSONDecoder().decode(SavedSession.self, from: Data(contentsOf: target))
  check(saved.tabs == model.tabs.map(\.saved) && saved.selected == selected, "the complete imported session is on disk before commit returns")
  let permissions = (try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue
  check(permissions == 0o600, "imported session documents are private to the user")
  model.tabs.last!.title = "Edited after import"
  let repeated = try await model.previewSessionImport(source)
  check(repeated.addedTabs == 0 && repeated.alreadyPresent == 2, "a repeated snapshot preview identifies existing imported tabs")
  check(try model.commitSessionImport(repeated) == 0 && model.tabs.last!.title == "Edited after import", "reimport does not duplicate IDs or overwrite the user's later edits")
  let rotatedDirectory = root.appendingPathComponent("Rotated Sessions")
  try FileManager.default.createDirectory(at: rotatedDirectory, withIntermediateDirectories: true)
  let rotatedFile = rotatedDirectory.appendingPathComponent("Session_200")
  let rotatedCommands = SessionImportFixture.window(20)
   + SessionImportFixture.tab(21, window: 20)
   + SessionImportFixture.command(12, SessionImportFixture.int(21) + Data([1, 0, 0, 0]))
   + SessionImportFixture.tab(22, window: 20, index: 1)
   + SessionImportFixture.tab(23, window: 20, index: 2)
   + SessionImportFixture.tab(24, window: 20, index: 3, url: "https://fresh.test/")
  try SessionImportFixture.file(rotatedCommands).write(to: rotatedFile)
  let rotated = try await model.previewSessionImport(rotatedDirectory)
  check(rotated.newTabs.map(\.sourceTabID) == [23, 24] && rotated.alreadyPresent == 2,
        "the latest session matches open tabs one-to-one and keeps extra copies in source order")
  let direct = try await model.previewSessionImport(rotatedFile)
  check(direct.addedTabs == 4, "an explicit snapshot preserves its own tab identities")
  model.tabs.last!.pinned = true
  do { _ = try model.commitSessionImport(rotated); preconditionFailure("changed pin committed") }
  catch { print("PASS changing a matching tab's pin invalidates the latest session preview") }
  model.tabs.last!.pinned = false
  var faviconWriter: OpaquePointer?
  precondition(sqlite3_open(faviconCache.path, &faviconWriter) == SQLITE_OK)
  precondition(sqlite3_exec(faviconWriter, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
  let lockedCache = try await model.previewSessionImport(source)
  sqlite3_close(faviconWriter)
  check(lockedCache.alreadyPresent == 2 && lockedCache.favicons.isEmpty, "a locked favicon cache leaves the session preview usable")
  let stale = try await model.previewSessionImport(source)
  model.tabs.append(BrowserTab(.init(id: "concurrent-tab", url: "https://concurrent.test/", title: "Concurrent", pinned: false)))
  let concurrent = model.tabs.map(\.saved)
  do { _ = try model.commitSessionImport(stale); preconditionFailure("stale list committed") } catch { print("PASS a changed destination tab list rejects the stale session preview") }
  check(model.tabs.map(\.saved) == concurrent, "rejected stale import leaves the destination intact")
  let oldProfile = try await model.previewSessionImport(source)
  model.pendingSessionImport = oldProfile
  model.switchProfile("work")
  let workTabs = model.tabs.map(\.saved)
  check(model.pendingSessionImport == nil, "switching profile clears its pending migration capability")
  do { _ = try model.commitSessionImport(oldProfile); preconditionFailure("cross-profile import committed") } catch { print("PASS another profile cannot commit an old session preview") }
  check(model.tabs.map(\.saved) == workTabs, "cross-profile import rejection preserves work-profile tabs")
  model.switchProfile("personal")
  var roundTripRejected = false
  do { _ = try model.commitSessionImport(oldProfile) } catch { roundTripRejected = true }
  guard roundTripRejected else { throw NSError(domain: "TAIGA.SessionTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "An old migration preview survived a profile round trip"]) }
  print("PASS returning to the old profile cannot revive a previous migration capability")
  model.switchProfile("work")
  let workPreview = try await model.previewSessionImport(source)
  model.finalizingQuit = true
  do { _ = try model.commitSessionImport(workPreview); preconditionFailure("quitting import committed") } catch { print("PASS import cannot commit during application shutdown") }
  model.finalizingQuit = false
  let blockedTarget = root.appendingPathComponent("session-work.json")
  if FileManager.default.fileExists(atPath: blockedTarget.path) { try FileManager.default.moveItem(at: blockedTarget, to: root.appendingPathComponent("previous-work-session")) }
  try FileManager.default.createDirectory(at: blockedTarget, withIntermediateDirectories: false)
  do { _ = try model.commitSessionImport(workPreview); preconditionFailure("failed save changed model") } catch { print("PASS an unwritable session destination fails the import") }
  check(model.tabs.map(\.saved) == workTabs && model.selected == workTabs[0].id, "failed persistence cannot leave a partially imported native model")
  try FileManager.default.removeItem(at: blockedTarget)
  let bad = Data("damaged current session".utf8); try bad.write(to: blockedTarget)
  do { _ = try model.commitSessionImport(workPreview); preconditionFailure("damaged destination overwritten") } catch { print("PASS import refuses to overwrite a damaged session document") }
  check(try Data(contentsOf: blockedTarget) == bad && model.tabs.map(\.saved) == workTabs, "a damaged session is preserved for recovery")
  model.save()
  guard try Data(contentsOf: blockedTarget) == bad else { throw NSError(domain: "TAIGA.SessionTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ordinary autosave overwrote the damaged recovery document"]) }
  print("PASS ordinary autosave cannot overwrite a damaged recovery document")
  check(model.sessionStoreError != nil, "a damaged session exposes a persistent recovery error")
  try FileManager.default.removeItem(at: blockedTarget)
  check(try model.commitSessionImport(workPreview) == 2 && model.sessionStoreError == nil, "fixing the destination allows the original reviewed import")
  model.save(); model.restore()
  check(model.tabs.count == workTabs.count + 2 && model.tabs.suffix(2).allSatisfy { !$0.live }, "cold restore retains every imported tab without eager loading")
  check(model.tabs.suffix(2).allSatisfy { $0.favicon != nil }, "cold restore displays imported icons before loading the pages")
  let ordinarySelection = model.selected
  let popup = BrowserTab(.init(id: "orphan-popup", url: "https://popup.test/", title: "Transient", pinned: false))
  popup.transient = true; popup.openerID = "no-longer-present"; model.tabs.append(popup); model.selected = popup.id
  model.save()
  let popupSaved = try JSONDecoder().decode(SavedSession.self, from: Data(contentsOf: blockedTarget))
  check(popupSaved.selected == ordinarySelection && !popupSaved.tabs.contains { $0.id == popup.id }, "saving a transient popup with a missing opener retains a valid ordinary selection")
  model.tabs.removeLast(); model.selected = ordinarySelection
  let sessions = root.appendingPathComponent("Sessions"); try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
  try fixture.write(to: sessions.appendingPathComponent("Session_99"))
  let newest = SessionImportFixture.file(SessionImportFixture.window(10) + SessionImportFixture.tab(11, url: "https://newest.test/"))
  try newest.write(to: sessions.appendingPathComponent("Session_1000"))
  let snapshot = try SessionImportStore.readImport(sessions)
  check(snapshot.source.lastPathComponent == "Session_1000" && snapshot.session.tabs[0].url == "https://newest.test/", "directory import chooses the latest numeric session generation")
  check(snapshot.favicons.isEmpty, "an icon mapped to another page on the same site is not imported")
  let link = root.appendingPathComponent("Session Link"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
  check(try SessionImportStore.readImport(link).session.tabs.map(\.id) == SessionImportStore.readImport(source).session.tabs.map(\.id), "symlink aliases cannot create duplicate identities for the same snapshot")
  let large = root.appendingPathComponent("Sparse Large Session"); _ = FileManager.default.createFile(atPath: large.path, contents: nil)
  let handle = try FileHandle(forWritingTo: large); try handle.truncate(atOffset: UInt64(64 * 1024 * 1024 + 1)); try handle.close()
  do { _ = try SessionImportStore.readImport(large); preconditionFailure("oversized file read") } catch SessionImportFailure.tooLarge { print("PASS oversized source files are rejected before reading their contents") }
  do { try SessionImportStore(directory: root).saveSession(saved, profile: "../outside"); preconditionFailure("profile escaped") } catch { print("PASS session import paths cannot escape the selected profile directory") }
  let cancelled = Task.detached {
   withUnsafeCurrentTask { $0?.cancel() }
   return try SessionImportStore.readImport(source)
  }
  do { _ = try await cancelled.value; preconditionFailure("cancelled read returned an import") } catch is CancellationError { print("PASS cancelling a source read cannot return a migration snapshot") }
  let store = SessionImportStore(directory: root)
  let cancelledStorage = Task.detached {
   withUnsafeCurrentTask { $0?.cancel() }
   guard let existing = try store.loadSession(profile: "personal") else { throw SessionStorageFailure.unreadable }
   try store.saveSession(existing, profile: "personal")
   return existing.tabs.count
  }
  check(try await cancelledStorage.value > 0, "cancelling unrelated asynchronous work cannot label valid synchronous session storage as damaged")
  let fifo = root.appendingPathComponent("Own source FIFO")
  guard mkfifo(fifo.path, mode_t(0o600)) == 0 else { throw POSIXError(.EIO) }
  let rejected = try await Task.detached { try rejectsNonregularSource(fifo) }.value
  check(rejected, "a FIFO source is rejected before opening can block the importer")
  let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".session-import-") }
  check(leftovers.isEmpty, "successful and failed import transactions leave no staging documents")
  let beforeCommand = model.tabs.map(\.saved), beforeCommandSelection = model.selected
  let response = try await model.sessionMigrationCommand(["operation": "preview_tabs", "path": source.path]) as! [String: Any]
  let previewID = response["previewID"] as! String
  check(response["tabs"] as? Int == 2 && response["added"] as? Int == 0 && response["alreadyPresent"] as? Int == 2, "migration command reports reviewed source and destination counts")
  check((response["items"] as? [[String: Any]])?.count == 2 && response["limitations"] is String, "migration command exposes actual tab items and scope limitations")
  _ = try await model.sessionMigrationCommand(["operation": "cancel_import"])
  do { _ = try await model.sessionMigrationCommand(["operation": "import_tabs", "previewID": previewID]); preconditionFailure("cancelled capability committed") } catch { print("PASS cancelled MCP migration capability cannot be used") }
  do { _ = try await model.sessionMigrationCommand(["operation": "preview_tabs", "path": "relative/Session_1"]); preconditionFailure("relative source accepted") } catch { print("PASS migration command rejects ambiguous relative source paths") }
  let reviewed = try await model.sessionMigrationCommand(["operation": "preview_tabs", "path": source.path]) as! [String: Any]
  do { _ = try await model.sessionMigrationCommand(["operation": "import_tabs", "previewID": "unrelated"]); preconditionFailure("wrong capability committed") } catch { print("PASS migration command requires the exact reviewed preview ID") }
  let committed = try await model.sessionMigrationCommand(["operation": "import_tabs", "previewID": reviewed["previewID"]!]) as! [String: Any]
  check(committed["added"] as? Int == 0 && model.pendingSessionImport == nil, "migration command consumes its preview after a repeated import")
  check(model.tabs.map(\.saved) == beforeCommand && model.selected == beforeCommandSelection, "preview cancellation and repeated MCP import leave existing pages intact")
  let selectiveSource = root.appendingPathComponent("Session_2000")
  try fixture.write(to: selectiveSource)
  let selective = try await model.sessionMigrationCommand(["operation": "preview_tabs", "path": selectiveSource.path]) as! [String: Any]
  let available = selective["items"] as! [[String: Any]]
  let chosen = available.first { $0["pinned"] as? Bool == true }!["id"] as! String
  for rejected in [["outside-preview"], [chosen, chosen], []] {
   do {
    _ = try await model.sessionMigrationCommand(["operation": "import_tabs", "previewID": selective["previewID"]!, "tabIDs": rejected])
    preconditionFailure("invalid selection committed")
   } catch { }
  }
  check(model.tabs.map(\.saved) == beforeCommand && model.pendingSessionImport != nil, "invalid tab selections leave the preview and destination intact")
  let partial = try await model.sessionMigrationCommand(["operation": "import_tabs", "previewID": selective["previewID"]!, "tabIDs": [chosen]]) as! [String: Any]
  check(partial["added"] as? Int == 1 && model.tabs.last?.id == chosen && model.tabs.last?.pinned == true,
        "the migration command imports exactly the selected tab with its pin")
  check(Array(model.tabs.dropLast()).map(\.saved) == beforeCommand && model.selected == beforeCommandSelection && model.tabs.last?.live == false,
        "selective import retains existing tabs and leaves the selected source page unloaded")
  do { _ = try await model.sessionMigrationCommand(["operation": "invented"]); preconditionFailure("unknown migration accepted") } catch { print("PASS migration command rejects unknown operations") }
  try bad.write(to: blockedTarget); model.restore(); model.save()
  let retained = try Data(contentsOf: blockedTarget)
  check(model.sessionStoreError != nil && retained == bad, "cold recovery of a malformed session cannot replace it with a new-tab document")
 }
}
