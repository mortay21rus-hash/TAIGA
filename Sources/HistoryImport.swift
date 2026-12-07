import Foundation
import SQLite3

struct ImportedHistoryPage: Equatable, Sendable {
 let sourceID: Int64
 let url: String
 let title: String
 let visitCount: Int64
 let typedCount: Int64
 let lastVisitMicroseconds: Int64
 let hidden: Bool
}
struct ImportedHistoryVisit: Equatable, Sendable {
 let sourceID: Int64
 let pageID: Int64
 let timeMicroseconds: Int64
 let fromVisit: Int64
 let transition: Int64
 let durationMicroseconds: Int64
}
struct ImportedHistorySnapshot: Sendable {
 let source: URL
 let pages: [ImportedHistoryPage]
 let visits: [ImportedHistoryVisit]
 let skippedPages: Int
 let skippedVisits: Int
}
struct ImportedDownload: Sendable {
 enum State: Int64, Codable, Sendable {
  case inProgress = 0, complete = 1, cancelled = 2, interrupted = 4
 }
 let guid: UUID
 let path: String
 let startMicroseconds: Int64
 let state: State
 let sourceHost: String?
}
struct ImportedDownloadSnapshot: Sendable {
 let source: URL
 let entries: [ImportedDownload]
}
enum HistoryImportFailure: LocalizedError {
 case locked, invalid, unsupported, tooLarge
 var errorDescription: String? {
  switch self {
  case .locked: "История исходного браузера занята. Закрой исходный браузер обычным способом и подготовь перенос ещё раз."
  case .invalid: "Не удалось прочитать целую базу истории. Исходный файл не изменён."
  case .unsupported: "Формат истории не поддерживается. Выбери файл History из исходного браузера."
  case .tooLarge: "История превышает безопасный предел переноса по размеру или количеству записей."
  }
 }
}

enum HistoryImport {
 private static func openSnapshot(_ source: URL, tables: [String]) throws -> (URL, HistoryReadConnection) {
  try Task.checkCancellation()
  guard source.isFileURL else { throw HistoryImportFailure.invalid }
  let source = source.standardizedFileURL.resolvingSymlinksInPath()
  let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
  guard values.isRegularFile == true, let size = values.fileSize else { throw HistoryImportFailure.invalid }
  guard size <= 256 * 1024 * 1024 else { throw HistoryImportFailure.tooLarge }
  let connection = try HistoryReadConnection(source)
  // A real SQLite read transaction supplies a consistent snapshot, including
  // WAL when present. Never use immutable/nolock to bypass a live owner's lock.
  try connection.execute("BEGIN")
  for table in tables {
   guard try connection.isOrdinaryTable(table) else { throw HistoryImportFailure.unsupported }
  }
  return (source, connection)
 }
 static func read(_ source: URL) throws -> ImportedHistorySnapshot {
  let (source, connection) = try openSnapshot(source, tables: ["urls", "visits"])
  defer { try? connection.execute("ROLLBACK") }
  var pages: [ImportedHistoryPage] = [], visits: [ImportedHistoryVisit] = []
  var sourceIDs = Set<Int64>(), retainedIDs = Set<Int64>(), sourceVisitIDs = Set<Int64>()
  var skippedPages = 0, skippedVisits = 0, textBytes = 0
  try connection.rows("SELECT id,url,title,visit_count,typed_count,last_visit_time,hidden FROM urls ORDER BY id") { row in
   try Task.checkCancellation()
   guard sourceIDs.count < 200_000 else { throw HistoryImportFailure.tooLarge }
   let id = try row.integer(0), url = try row.text(1), title = try row.text(2, nullable: true)
   let count = try row.integer(3), typed = try row.integer(4), time = try row.integer(5), hidden = try row.integer(6)
   guard id > 0, sourceIDs.insert(id).inserted, count >= 0, typed >= 0, time >= 0, hidden == 0 || hidden == 1 else { throw HistoryImportFailure.invalid }
   textBytes += url.utf8.count + title.utf8.count
   guard textBytes <= 128 * 1024 * 1024 else { throw HistoryImportFailure.tooLarge }
   guard time > 0, transferable(url) else { skippedPages += 1; return }
   retainedIDs.insert(id)
   pages.append(.init(sourceID: id, url: url, title: title, visitCount: count, typedCount: typed, lastVisitMicroseconds: time, hidden: hidden != 0))
  }
  try connection.rows("SELECT id,url,visit_time,from_visit,transition,visit_duration FROM visits ORDER BY id") { row in
   try Task.checkCancellation()
   guard sourceVisitIDs.count < 1_000_000 else { throw HistoryImportFailure.tooLarge }
   let id = try row.integer(0), page = try row.integer(1), time = try row.integer(2), from = try row.integer(3), transition = try row.integer(4), duration = try row.integer(5)
   guard id > 0, sourceVisitIDs.insert(id).inserted, sourceIDs.contains(page), time > 0, from >= 0,
         transition >= Int64(Int32.min), transition <= Int64(UInt32.max), duration >= 0 else { throw HistoryImportFailure.invalid }
   guard retainedIDs.contains(page) else { skippedVisits += 1; return }
   visits.append(.init(sourceID: id, pageID: page, timeMicroseconds: time, fromVisit: from, transition: transition, durationMicroseconds: duration))
  }
  try Task.checkCancellation()
  return .init(source: source, pages: pages, visits: visits, skippedPages: skippedPages, skippedVisits: skippedVisits)
 }
 static func readDownloads(_ source: URL) throws -> ImportedDownloadSnapshot {
  let (source, connection) = try openSnapshot(source, tables: ["downloads"])
  defer { try? connection.execute("ROLLBACK") }
  var entries: [ImportedDownload] = [], known = Set<UUID>()
  var pathBytes = 0
  let chain = try connection.columns(in: "downloads_url_chains")
  let hasChain = Set(["id", "chain_index", "url"]).isSubset(of: chain)
  let tabURL = try connection.columns(in: "downloads").contains("tab_url") ? "d.tab_url" : "NULL"
  let originalURL = hasChain ? "c.url" : "NULL"
  let join = hasChain ? "LEFT JOIN downloads_url_chains AS c ON c.id=d.id AND c.chain_index=0" : ""
  try connection.rows("""
   SELECT d.guid,d.target_path,d.current_path,d.start_time,d.state,\(originalURL),\(tabURL)
   FROM downloads AS d \(join)
   WHERE d.transient=0 ORDER BY d.start_time DESC,d.id DESC
   """) { row in
   guard entries.count < 200_000 else { throw HistoryImportFailure.tooLarge }
   let start = try row.integer(3)
   guard let guid = UUID(uuidString: try row.text(0)), known.insert(guid).inserted,
         let state = ImportedDownload.State(rawValue: try row.integer(4)), start > 0
   else { throw HistoryImportFailure.invalid }
   let target = try row.text(1), current = try row.text(2)
   pathBytes += target.utf8.count + current.utf8.count
   guard pathBytes <= 128 * 1024 * 1024 else { throw HistoryImportFailure.tooLarge }
   let path = [target, current].first { $0.hasPrefix("/") && $0 != "/" } ?? ""
   let host = downloadHost(row.shortText(5)) ?? downloadHost(row.shortText(6))
   entries.append(.init(guid: guid, path: path, startMicroseconds: start, state: state, sourceHost: host))
  }
  try Task.checkCancellation()
  return .init(source: source, entries: entries)
 }
 static func readFavicons(_ source: URL, addresses: [String], addressLimit: Int = 256, decode: (Data) -> Data?) throws -> [String: Data] {
  let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
  guard values.isRegularFile == true, values.isSymbolicLink != true else { return [:] }
  let (_, connection) = try openSnapshot(source, tables: ["icon_mapping", "favicon_bitmaps"])
  defer { try? connection.execute("ROLLBACK") }
  let query = """
   SELECT b.image_data FROM icon_mapping AS m
   JOIN favicon_bitmaps AS b ON b.icon_id=m.icon_id
   WHERE m.page_url=?1 AND b.width BETWEEN 1 AND 256 AND b.height BETWEEN 1 AND 256
   AND typeof(b.image_data)='blob' AND length(b.image_data) BETWEEN 1 AND 65536
   ORDER BY abs(b.width-32)+abs(b.height-32), b.last_updated DESC, b.id
   LIMIT 8
   """
  var images: [String: Data] = [:], attempted = Set<String>()
  var remainingBytes = 2 * 1024 * 1024
  for address in addresses.prefix(addressLimit) {
   try Task.checkCancellation()
   guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
         let host = url.host, !host.isEmpty, attempted.insert(address).inserted else { continue }
   try connection.rows(query, parameter: address) { row in
    guard images[address] == nil, let bytes = row.blob(0), let image = decode(bytes),
          image.count <= remainingBytes else { return }
    images[address] = image
    remainingBytes -= image.count
   }
   if remainingBytes == 0 { break }
  }
  return images
 }
 private static func transferable(_ text: String) -> Bool {
  guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return false }
  return ((scheme == "http" || scheme == "https") && !(url.host ?? "").isEmpty) || scheme == "file"
 }

 private static func downloadHost(_ text: String?) -> String? {
  guard let text else { return nil }
  let address = text.hasPrefix("blob:") ? String(text.dropFirst(5)) : text
  guard let url = URLComponents(string: address), let scheme = url.scheme?.lowercased(),
        scheme == "http" || scheme == "https", let host = url.host, (1...253).contains(host.utf8.count),
        host.rangeOfCharacter(from: invalidHostCharacters) == nil else { return nil }
  return host.lowercased()
 }

 private static let invalidHostCharacters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
  .union(CharacterSet(charactersIn: "/\\@?#%"))
}

final class HistoryReadConnection {
 private let database: OpaquePointer
 init(_ source: URL) throws {
  var handle: OpaquePointer?
  let result = sqlite3_open_v2(source.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
  guard result == SQLITE_OK, let handle else { if let handle { sqlite3_close(handle) }; throw Self.failure(result) }
  sqlite3_busy_timeout(handle, 250)
  sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 2 * 1024 * 1024)
  let configured = sqlite3_exec(handle, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF", nil, nil, nil)
  guard configured == SQLITE_OK else { sqlite3_close(handle); throw Self.failure(configured) }
  database = handle
 }
 deinit { sqlite3_close(database) }
 static func failure(_ code: Int32) -> HistoryImportFailure {
  if code & 0xff == SQLITE_BUSY || code & 0xff == SQLITE_LOCKED { return .locked }
  if code & 0xff == SQLITE_TOOBIG { return .tooLarge }
  return .invalid
 }
 func execute(_ sql: String) throws {
  let result = sqlite3_exec(database, sql, nil, nil, nil)
  guard result == SQLITE_OK else { throw Self.failure(result) }
 }
 func isOrdinaryTable(_ table: String) throws -> Bool {
  var valid = false
  try rows("SELECT type, sql FROM sqlite_schema WHERE name=?1", parameter: table) { row in
   let type = try row.text(0), sql = try row.text(1, nullable: true)
   valid = type == "table" && !sql.uppercased().contains("CREATE VIRTUAL TABLE")
  }
  return valid
 }
 func columns(in table: String) throws -> Set<String> {
  guard try isOrdinaryTable(table) else { return [] }
  var names = Set<String>()
  try rows("SELECT name FROM pragma_table_info(?1)", parameter: table) { names.insert(try $0.text(0)) }
  return names
 }
 func rows(_ sql: String, parameter: String? = nil, visit: (HistoryReadRow) throws -> Void) throws {
  var statement: OpaquePointer?
  let prepared = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
  defer { if let statement { sqlite3_finalize(statement) } }
  guard prepared == SQLITE_OK, let statement else {
   if prepared == SQLITE_ERROR { throw HistoryImportFailure.unsupported }
   throw Self.failure(prepared)
  }
  if let parameter {
   let result = parameter.withCString {
    sqlite3_bind_text(statement, 1, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
   }
   guard result == SQLITE_OK else { throw Self.failure(result) }
  }
  while true {
   try Task.checkCancellation()
   let result = sqlite3_step(statement)
   if result == SQLITE_DONE { break }
   guard result == SQLITE_ROW else { throw Self.failure(result) }
   try visit(.init(statement: statement))
  }
 }
}
struct HistoryReadRow {
 let statement: OpaquePointer
 func blob(_ column: Int32) -> Data? {
  guard sqlite3_column_type(statement, column) == SQLITE_BLOB,
        let bytes = sqlite3_column_blob(statement, column) else { return nil }
  return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
 }
 func integer(_ column: Int32) throws -> Int64 {
  guard sqlite3_column_type(statement, column) == SQLITE_INTEGER else { throw HistoryImportFailure.invalid }
  return sqlite3_column_int64(statement, column)
 }
 func shortText(_ column: Int32) -> String? {
  guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
        (1...16_384).contains(sqlite3_column_bytes(statement, column)) else { return nil }
  return try? text(column)
 }
 func text(_ column: Int32, nullable: Bool = false) throws -> String {
  if nullable && sqlite3_column_type(statement, column) == SQLITE_NULL { return "" }
  guard sqlite3_column_type(statement, column) == SQLITE_TEXT, let bytes = sqlite3_column_text(statement, column) else { throw HistoryImportFailure.invalid }
  let count = Int(sqlite3_column_bytes(statement, column))
  guard let value = String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8), !value.contains("\0") else { throw HistoryImportFailure.invalid }
  return value
 }
}
