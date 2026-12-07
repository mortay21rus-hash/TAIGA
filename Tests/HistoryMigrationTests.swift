import AppKit
import SQLite3

@main struct HistoryMigrationTests {
 @MainActor static func main() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-history-model-" + UUID().uuidString)
  let suite = "app.taiga.history-tests." + UUID().uuidString
  setenv("TAIGA_DATA_DIR", root.path, 1); setenv("TAIGA_DEFAULTS_SUITE", suite, 1)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite); TestEngine.protocolCall = nil }
  func check(_ result: Bool, _ name: String) { precondition(result, name); print("PASS \(name)") }
  let source = root.appendingPathComponent("History")
  var db: OpaquePointer?; precondition(sqlite3_open(source.path, &db) == SQLITE_OK)
  let sql = "CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT,visit_count INTEGER,typed_count INTEGER,last_visit_time INTEGER,hidden INTEGER); CREATE TABLE visits(id INTEGER PRIMARY KEY,url INTEGER,visit_time INTEGER,from_visit INTEGER,transition INTEGER,visit_duration INTEGER); INSERT INTO urls VALUES(1,'https://history.test/','History',4,2,13438569600000123,0); INSERT INTO visits VALUES(10,1,13438569600000123,0,1,1234);"
  precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK); sqlite3_close(db)
  let model = BrowserModel(engine: .init(features: .init(browserProtocolControl: true, persistentExtensions: true, historyImport: true)))
  model.engineControlLive = true; model.extensionsReady = true
  let original = model.tabs.map(\.saved), selected = model.selected
  TestEngine.reset()
  let preview = try await model.previewHistoryImport(source)
  check(preview.snapshot.pages.count == 1 && preview.snapshot.visits.count == 1 && model.tabs.map(\.saved) == original, "history preview captures source counts without touching destination tabs")
  var pending: (String, Int, String, String)?
  TestEngine.protocolCall = { pending = ($0, $1, $2, $3) }
  let job = try model.startHistoryImport(preview)
  for _ in 0..<100 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  check(job.status == .running && model.historyImportBusy && pending?.2 == "Extensions.importHistory", "history import starts a pollable job through the owning Chromium service")
  let payload = try JSONSerialization.jsonObject(with: Data(pending!.3.utf8)) as! [String: Any]
  let page = (payload["pages"] as! [[String: Any]])[0], visit = (payload["visits"] as! [[String: Any]])[0]
  check(page["lastVisit"] as? String == "13438569600000123" && visit["time"] as? String == "13438569600000123", "history protocol encodes exact source timestamps as decimal strings")
  check(pending?.0 == "control-personal" && TestEngine.creates.isEmpty && model.selected == selected, "history transfer uses the exact profile control target without navigating source sites")
  do { _ = try model.startHistoryImport(preview); preconditionFailure("concurrent import accepted") } catch { print("PASS a running history transaction rejects concurrent imports") }
  model.switchProfile("work")
  check(model.profile == "personal" && model.isTransitioning && TestEngine.closes.isEmpty, "profile switching defers until the running history transaction has a receipt")
  let call = pending!; pending = nil
  model.receive(["event": "devtools", "tab": call.0, "generation": model.engineControlGeneration, "id": call.1, "success": true, "payload": "{\"pages\":1,\"visits\":1}"])
  for _ in 0..<100 where model.historyImportBusy { try await Task.sleep(for: .milliseconds(5)) }
  check(model.historyImportJob?.status == .succeeded && model.historyImportJob?.addedVisits == 1 && !model.historyImportBusy, "a matching committed backend receipt completes the migration job")
  check(TestEngine.closes.contains("control-personal"), "a deferred profile transition begins only after the history receipt")
  model.receive(["event": "closed", "tab": "control-personal", "generation": model.engineControlGeneration])
  check(model.profile == "work", "the deferred profile transition completes without changing the import's owning profile")
  do { _ = try model.startHistoryImport(preview); preconditionFailure("old profile accepted") } catch { print("PASS an earlier profile cannot reuse a history preview") }
  model.engineControlLive = true; model.extensionsReady = true; model.extensionsLoading = false
  let newer = try await model.previewHistoryImport(source)
  let failed = try model.startHistoryImport(newer)
  for _ in 0..<100 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
  let bad = pending!; pending = nil
  model.receive(["event": "devtools", "tab": bad.0, "generation": model.engineControlGeneration, "id": bad.1, "success": false, "payload": "{\"message\":\"Transport disconnected\"}"])
  for _ in 0..<100 where model.historyImportBusy { try await Task.sleep(for: .milliseconds(5)) }
  check(model.historyImportJob?.id == failed.id && model.historyImportJob?.status == .uncertain, "a lost protocol receipt never claims that history was imported or unchanged")
  precondition(sqlite3_open(source.path, &db) == SQLITE_OK)
  precondition(sqlite3_exec(db, "UPDATE urls SET visit_count=2147483648", nil, nil, nil) == SQLITE_OK); sqlite3_close(db)
  let unrepresentable = try await model.previewHistoryImport(source)
  var preparationJob: HistoryImportJob?
  do { preparationJob = try model.startHistoryImport(unrepresentable) } catch { }
  guard preparationJob != nil else { throw NSError(domain: "TAIGA.HistoryTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Wire preparation must run in the background job, not in its synchronous caller"]) }
  for _ in 0..<100 where model.historyImportBusy { try await Task.sleep(for: .milliseconds(5)) }
  check(model.historyImportJob?.status.rawValue == "failed" && pending == nil, "a wire preparation failure reports a definite failure before any destination request")
  let oldEngine = BrowserModel()
  let unsupported = try await oldEngine.previewHistoryImport(source)
  do { _ = try oldEngine.startHistoryImport(unsupported); preconditionFailure("old engine accepted") } catch { print("PASS an engine without history import capability cannot start a transfer") }
  let reviewed = try await model.historyMigrationCommand(["operation": "preview_history", "path": source.path]) as! [String: Any]
  check(reviewed["pages"] as? Int == 1 && reviewed["visits"] as? Int == 1, "history MCP preview returns source counts without exporting browsing content")
  _ = try await model.historyMigrationCommand(["operation": "cancel_history"])
  do { _ = try await model.historyMigrationCommand(["operation": "import_history", "previewID": reviewed["previewID"]!]); preconditionFailure("cancelled history committed") } catch { print("PASS cancelling a history preview invalidates its MCP capability") }
  do { _ = try await model.historyMigrationCommand(["operation": "history_status", "jobID": "wrong"]); preconditionFailure("unrelated receipt returned") } catch { print("PASS history status validates a requested job identifier") }

  precondition(sqlite3_open(source.path, &db) == SQLITE_OK)
  let archived = (1...205).map { index in
   "(\(index),'\(UUID().uuidString)','/Downloads/archive-\(index).zip','',\(13438569600000123 + index),1,0)"
  }.joined(separator: ",")
  let downloadSQL = """
  CREATE TABLE downloads(id INTEGER PRIMARY KEY,guid TEXT,target_path TEXT,current_path TEXT,start_time INTEGER,state INTEGER,transient INTEGER);
  INSERT INTO downloads VALUES \(archived);
  """
  precondition(sqlite3_exec(db, downloadSQL, nil, nil, nil) == SQLITE_OK); sqlite3_close(db)
  let downloadPreview = try await model.previewDownloadImport(source)
  check(downloadPreview.snapshot.entries.count == 205 && model.downloads.isEmpty, "download history preview has no destination writes")
  model.receive(["event": "download", "id": 18, "profile": "work", "name": "Native download", "path": "/Downloads/native.zip", "percent": 20])
  let activeID = model.downloads.first?.id
  let imported = try model.commitDownloadImport(downloadPreview)
  check(imported.added == 205 && imported.sourceHostsAdded == 0 && model.downloads.first?.id == activeID && model.downloads.count == 206,
        "import merges the current active download with every archived record")
  check(model.downloads[1].sourceStartMicroseconds == 13_438_569_600_000_328 &&
        model.downloads[1].sourceState == .complete && model.downloads[1].engineSession.isEmpty,
        "imported timestamps and terminal state persist without active transfer identifiers")
  model.receive(["event": "download", "id": 19, "profile": "work", "name": "Next download", "path": "/Downloads/next.zip", "percent": 100, "complete": true])
  check(model.downloads.count == 207 && model.downloads.first?.name == "Next download",
        "a new browser download keeps the complete imported history")
  let secondImport = try model.commitDownloadImport(downloadPreview)
  check(secondImport.isEmpty && model.downloads.count == 207, "repeating a download import does not duplicate archived GUIDs")
  precondition(sqlite3_open(source.path, &db) == SQLITE_OK)
  let hostsSQL = """
  CREATE TABLE downloads_url_chains(id INTEGER,chain_index INTEGER,url TEXT,PRIMARY KEY(id,chain_index));
  INSERT INTO downloads_url_chains VALUES(205,0,'https://files.example.test/path?signature=fixture'),
   (204,0,'https://other.example.test/path');
  UPDATE downloads SET start_time=start_time-10 WHERE id=204;
  """
  precondition(sqlite3_exec(db, hostsSQL, nil, nil, nil) == SQLITE_OK); sqlite3_close(db)
  let hostPreview = try await model.previewDownloadImport(source)
  let existingIDs = model.downloads.map(\.id)
  check(model.downloadImportChanges(hostPreview).sourceHostsAdded == 1 && model.downloads.allSatisfy { $0.sourceHost == nil },
        "host backfill preview matches the exact archived identity without altering records")
  let filled = try model.commitDownloadImport(hostPreview)
  check(filled.added == 0 && filled.sourceHostsAdded == 1 && model.downloads.map(\.id) == existingIDs &&
        model.downloads.compactMap(\.sourceHost) == ["files.example.test"],
        "backfill adds only the missing host and preserves active, conflicting and unrelated download rows")
  precondition(sqlite3_open(source.path, &db) == SQLITE_OK)
  precondition(sqlite3_exec(db, "UPDATE downloads_url_chains SET url='https://changed.example.test/' WHERE id=205", nil, nil, nil) == SQLITE_OK)
  sqlite3_close(db)
  let repeatedPreview = try await model.previewDownloadImport(source)
  check(try model.commitDownloadImport(repeatedPreview).isEmpty && model.downloads.compactMap(\.sourceHost) == ["files.example.test"],
        "a later import keeps saved hosts")
  let reopened = BrowserModel()
  check(reopened.downloadsByProfile["work"]?.count == 207 && reopened.downloadsByProfile["personal"]?.isEmpty == true,
        "the imported history survives a cold model restore in its own profile")
  check(reopened.downloadsByProfile["work"]?.compactMap(\.sourceHost) == ["files.example.test"],
        "the imported host survives a cold model restore")
  let hiddenArchive = model.downloads.first { $0.sourceHost == "files.example.test" }!.id
  try model.removeDownloadFromList(hiddenArchive)
  let afterRemoval = try model.commitDownloadImport(repeatedPreview)
  check(afterRemoval.isEmpty && !model.downloads.contains(where: { $0.id == hiddenArchive }),
        "a repeated import keeps a removed archive entry out of the downloads list")
  model.profile = "personal"; model.restore()
  do { _ = try model.commitDownloadImport(downloadPreview); preconditionFailure("old download preview crossed profiles") }
  catch { print("PASS download import rejects a stale profile preview") }
  let corruptFile = root.appendingPathComponent("downloads-personal.json")
  let corruptData = Data("damaged download history".utf8)
  try corruptData.write(to: corruptFile)
  let corruptPreview = try await model.previewDownloadImport(source)
  do { _ = try model.commitDownloadImport(corruptPreview); preconditionFailure("corrupt download history overwritten") }
  catch { print("PASS download import refuses to overwrite an unreadable destination") }
  let unchanged = try Data(contentsOf: corruptFile)
  check(model.downloads.isEmpty && unchanged == corruptData,
        "failed download persistence leaves the live and cold state unchanged")
 }
}
