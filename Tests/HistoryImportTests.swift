import Foundation
import SQLite3
import CryptoKit

@main struct HistoryImportTests {
 static func execute(_ db: OpaquePointer, _ sql: String) throws {
  guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw NSError(domain: "Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]) }
 }
 static func fixture(_ file: URL) throws -> OpaquePointer {
  var db: OpaquePointer?
  guard sqlite3_open(file.path, &db) == SQLITE_OK, let db else { throw NSError(domain: "Fixture", code: 2) }
  try execute(db, "CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT,visit_count INTEGER,typed_count INTEGER,last_visit_time INTEGER,hidden INTEGER); CREATE TABLE visits(id INTEGER PRIMARY KEY,url INTEGER,visit_time INTEGER,from_visit INTEGER,transition INTEGER,visit_duration INTEGER);")
  return db
 }
 static func main() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-history-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  func check(_ result: Bool, _ name: String) { precondition(result, name); print("PASS \(name)") }
  let file = root.appendingPathComponent("History")
  let db = try fixture(file)
  try execute(db, "INSERT INTO urls VALUES(1,'https://example.test/page','Тайга 🌲',4,2,13438569600000123,0),(2,'javascript:alert(1)','unsafe',1,0,13438569600000124,0); INSERT INTO visits VALUES(10,1,13438569600000120,0,1,1234),(11,1,13438569600000123,10,-1610612736,5678),(12,2,13438569600000124,11,0,0);")
  sqlite3_close(db)
  let before = SHA256.hash(data: try Data(contentsOf: file))
  let snapshot = try HistoryImport.read(file)
  check(snapshot.pages.count == 1 && snapshot.visits.count == 2, "history snapshot retains individual visits for transferable source pages")
  check(snapshot.pages[0].title == "Тайга 🌲" && snapshot.pages[0].visitCount == 4 && snapshot.pages[0].typedCount == 2, "history titles and original aggregate counts survive decoding")
  check(snapshot.pages[0].lastVisitMicroseconds == 13_438_569_600_000_123 && snapshot.visits[0].timeMicroseconds == 13_438_569_600_000_120, "history preserves exact Chromium timestamps without floating-point conversion")
  check(snapshot.visits[1].fromVisit == 10 && snapshot.visits[1].transition == -1610612736 && snapshot.visits[1].durationMicroseconds == 5678, "history preserves visit linkage, transitions and duration")
  check(snapshot.skippedPages == 1 && snapshot.skippedVisits == 1, "unsafe history URL schemes are counted rather than replayed")
  check(SHA256.hash(data: try Data(contentsOf: file)) == before, "history reading leaves the source bytes unchanged")
  let locked = try fixture(root.appendingPathComponent("Locked History"))
  defer { sqlite3_close(locked) }
  try execute(locked, "BEGIN EXCLUSIVE")
  let start = Date()
  do { _ = try HistoryImport.read(root.appendingPathComponent("Locked History")); preconditionFailure("locked source read") } catch HistoryImportFailure.locked { print("PASS a locked source fails with an explicit clean-shutdown requirement") }
  check(Date().timeIntervalSince(start) < 2, "a source database lock has a bounded wait")
  try execute(locked, "ROLLBACK")
  let wrong = root.appendingPathComponent("Unknown schema")
  var wrongDB: OpaquePointer?; sqlite3_open(wrong.path, &wrongDB)
  try execute(wrongDB!, "CREATE TABLE urls(id INTEGER); CREATE TABLE visits(id INTEGER)"); sqlite3_close(wrongDB)
  do { _ = try HistoryImport.read(wrong); preconditionFailure("unknown schema read") } catch { print("PASS unsupported source history schema is rejected before migration") }
  let corrupt = root.appendingPathComponent("Corrupt History"); try Data("not a SQLite document".utf8).write(to: corrupt)
  do { _ = try HistoryImport.read(corrupt); preconditionFailure("corrupt history read") } catch { print("PASS corrupt history cannot become a successful empty import") }
  let invalid = root.appendingPathComponent("Invalid row"), invalidDB = try fixture(invalid)
  try execute(invalidDB, "INSERT INTO urls VALUES(1,'https://good.test/','Good',1,0,13438569600000123,0),(2,'https://bad.test/','Bad',-1,0,13438569600000123,0)"); sqlite3_close(invalidDB)
  do { _ = try HistoryImport.read(invalid); preconditionFailure("partial history returned") } catch { print("PASS an invalid later row aborts the complete source snapshot") }
  let wal = root.appendingPathComponent("WAL History"), walDB = try fixture(wal)
  try execute(walDB, "PRAGMA journal_mode=WAL; INSERT INTO urls VALUES(1,'https://committed.test/',NULL,1,0,13438569600000123,0); INSERT INTO visits VALUES(1,1,13438569600000123,0,0,0); BEGIN IMMEDIATE; INSERT INTO urls VALUES(2,'https://uncommitted.test/','Uncommitted',1,0,13438569600000123,0)")
  let walSnapshot = try HistoryImport.read(wal)
  check(walSnapshot.pages.count == 1 && walSnapshot.pages[0].title.isEmpty && walSnapshot.visits.count == 1, "WAL reading includes committed history and excludes an active writer's uncommitted rows")
  try execute(walDB, "ROLLBACK"); sqlite3_close(walDB)
  let oversized = root.appendingPathComponent("Large History"); _ = FileManager.default.createFile(atPath: oversized.path, contents: nil)
  let large = try FileHandle(forWritingTo: oversized); try large.truncate(atOffset: 256 * 1024 * 1024 + 1); try large.close()
  do { _ = try HistoryImport.read(oversized); preconditionFailure("oversized history read") } catch HistoryImportFailure.tooLarge { print("PASS oversized history is rejected before SQLite reads its contents") }
  let cancelled = Task.detached { withUnsafeCurrentTask { $0?.cancel() }; return try HistoryImport.read(file) }
  do { _ = try await cancelled.value; preconditionFailure("cancelled history read") } catch is CancellationError { print("PASS source history decoding observes cancellation") }

  let downloadsFile = root.appendingPathComponent("Download history")
  let downloadsDB = try fixture(downloadsFile)
  try execute(downloadsDB, """
  CREATE TABLE downloads(id INTEGER PRIMARY KEY,guid TEXT,target_path TEXT,current_path TEXT,start_time INTEGER,state INTEGER,transient INTEGER);
  INSERT INTO downloads VALUES
   (1,'b421eaf0-3581-4ab5-8854-35cf89952cb4','/Downloads/Тайга.zip','/Downloads/old.tmp',13438569600000123,1,0),
   (2,'b421eaf0-3581-4ab5-8854-35cf89952cb5','','',13438569600000124,2,0),
   (3,'b421eaf0-3581-4ab5-8854-35cf89952cb6','','/Downloads/interrupted.tmp',13438569600000125,4,0),
   (4,'b421eaf0-3581-4ab5-8854-35cf89952cb7','/Downloads/background','',13438569600000126,0,1);
  """)
  sqlite3_close(downloadsDB)
  let bytes = try Data(contentsOf: downloadsFile)
  let downloads = try HistoryImport.readDownloads(downloadsFile)
  check(downloads.entries.map(\.state) == [.interrupted, .cancelled, .complete], "download history preserves terminal states in source date order")
  check(downloads.entries.last?.startMicroseconds == 13_438_569_600_000_123, "download history retains exact source timestamps")
  check(downloads.entries.map(\.path) == ["/Downloads/interrupted.tmp", "", "/Downloads/Тайга.zip"], "download history uses the target path with a current path fallback")
  check(downloads.entries.last?.guid.uuidString.lowercased() == "b421eaf0-3581-4ab5-8854-35cf89952cb4", "download identity is independent of the database path")
  check(downloads.entries.allSatisfy { $0.sourceHost == nil }, "older download histories can omit origin metadata")
  check(try Data(contentsOf: downloadsFile) == bytes, "download history leaves source bytes unchanged")
  var origins: OpaquePointer?
  precondition(sqlite3_open(downloadsFile.path, &origins) == SQLITE_OK)
  try execute(origins!, """
   ALTER TABLE downloads ADD COLUMN tab_url TEXT;
   UPDATE downloads SET tab_url='https://page.example.test/view?token=fixture' WHERE id=3;
   CREATE TABLE downloads_url_chains(id INTEGER,chain_index INTEGER,url TEXT,PRIMARY KEY(id,chain_index));
   INSERT INTO downloads_url_chains VALUES
    (1,0,'https://fixture-user:fixture-password@Files.Example.Test:8443/download?signature=fixture'),
    (1,1,'https://redirect.example.test/download'),
    (2,0,'blob:https://Photos.Example.Test/4fae6949-5c13-472f-ab82-76f948990a71'),
    (3,0,'file:///fixture/private-file');
   """)
  sqlite3_close(origins)
  let withHosts = try HistoryImport.readDownloads(downloadsFile)
  check(withHosts.entries.map(\.sourceHost) == ["page.example.test", "photos.example.test", "files.example.test"],
        "download import retains only the original web host, blob origin or initiating page host")
 }
}
