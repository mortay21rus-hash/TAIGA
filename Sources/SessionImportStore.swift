import Foundation
import Darwin

enum SessionImportKind: String, Sendable {
 case open, closed
 var filePrefix: String { self == .open ? "Session_" : "Tabs_" }
}
struct SessionImportSnapshot: Sendable {
 let source: URL
 let session: ImportedBrowserSession
 let favicons: [String: Data]
 let fromDirectory: Bool
}
struct SessionImportPreview: Identifiable, Sendable {
 let id = UUID()
 let source: URL
 let profile: String
 let kind: SessionImportKind
 let revision: UUID
 let destinationTabIDs: [String]
 let session: ImportedBrowserSession
 let favicons: [String: Data]
 let navigationSupported: Bool
 let recoverableTabIDs: Set<String>
 let mergeOpenTabs: Bool
 let newTabs: [ImportedSessionTab]
 var addedTabs: Int { newTabs.count }
 var alreadyPresent: Int { session.tabs.count - addedTabs }
}
struct ClosedTabHistory: Codable {
 static let capacity = 100
 var tabs: [SavedTab] = []
 var importedIDs: Set<String> = []
}
enum SessionStorageFailure: LocalizedError {
 case unreadable, tooLarge
 var errorDescription: String? {
  switch self {
  case .unreadable: "Сохранённая сессия TAIGA не прочитана. Прежний файл оставлен для восстановления и не будет перезаписан."
  case .tooLarge: "Документ сессии TAIGA больше 20 МБ."
  }
 }
}
struct SessionImportStore: Sendable {
 let directory: URL

 static func importSource(_ arguments: [String: Any], description: String) throws -> URL {
  guard let path = arguments["path"] as? String, path.hasPrefix("/"), !path.contains("\0") else {
   throw BrowserFailure(message: "Укажите абсолютный путь к \(description).")
  }
  return URL(fileURLWithPath: path)
 }

 static func readImport(_ source: URL, kind: SessionImportKind = .open) throws -> SessionImportSnapshot {
  guard source.isFileURL else { throw SessionImportFailure.invalid }
  var file = source.standardizedFileURL.resolvingSymlinksInPath()
  var isDirectory: ObjCBool = false
  if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), isDirectory.boolValue {
   let files = try FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil)
   let candidates = files.compactMap { url -> (URL, UInt64)? in
    let name = url.lastPathComponent
    guard name.hasPrefix(kind.filePrefix), let generation = UInt64(name.dropFirst(kind.filePrefix.count)) else { return nil }
    return (url, generation)
   }
   guard let latest = candidates.max(by: { $0.1 < $1.1 }) else { throw SessionImportFailure.noTabs }
   file = latest.0.standardizedFileURL.resolvingSymlinksInPath()
  }
  let data = try readFile(file, limit: ChromiumSessionImport.maximumBytes, cancellable: true)
  let session = switch kind {
  case .open: try ChromiumSessionImport.parse(data, sourceID: file.path)
  case .closed: try ChromiumSessionImport.parseClosed(data, sourceID: file.deletingLastPathComponent().path)
  }
  let sessionsDirectory = file.deletingLastPathComponent()
  let profileDirectory = sessionsDirectory.lastPathComponent == "Sessions" ? sessionsDirectory.deletingLastPathComponent() : sessionsDirectory
  let faviconCache = profileDirectory.appendingPathComponent("Favicons")
  // Icons are optional. A missing, locked or unreadable cache leaves the
  // reviewed session import usable without making a network request.
  let favicons = (try? HistoryImport.readFavicons(faviconCache, addresses: session.tabs.map(\.url)) {
   MiniAppFavicon.png($0, maximumSourceDimension: 256)
  }) ?? [:]
  try Task.checkCancellation()
  return .init(source: file, session: session, favicons: favicons, fromDirectory: isDirectory.boolValue)
 }
 static func readFile(_ file: URL, limit: Int, cancellable: Bool) throws -> Data {
  // Opening a FIFO for ordinary blocking reads would hang before fstat could
  // reject it. Nonblocking open is harmless for regular files and keeps this
  // type check reachable for pipes and special files as well.
  let descriptor = Darwin.open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
  guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  defer { try? handle.close() }
  var before = stat(), after = stat()
  guard fstat(handle.fileDescriptor, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw SessionImportFailure.invalid }
  guard before.st_size <= limit else { throw SessionImportFailure.tooLarge }
  var data = Data()
  while data.count <= limit {
   if cancellable { try Task.checkCancellation() }
   guard let chunk = try handle.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty else { break }
   data.append(chunk)
  }
  if cancellable { try Task.checkCancellation() }
  guard fstat(handle.fileDescriptor, &after) == 0, before.st_size == after.st_size, data.count == after.st_size,
        before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
        before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw SessionImportFailure.invalid }
  return data
 }
 private func document(_ profile: String, prefix: String = "session") throws -> URL {
  guard ["personal", "work", "agent"].contains(profile) else { throw SessionImportFailure.invalid }
  return directory.appendingPathComponent("\(prefix)-\(profile).json")
 }
 private func validate(_ value: SavedSession) throws {
  guard Set(value.tabs.map(\.id)).count == value.tabs.count,
        value.tabs.allSatisfy({ !$0.id.isEmpty && !$0.url.isEmpty }) else { throw SessionStorageFailure.unreadable }
 }
 func loadSession(profile: String) throws -> SavedSession? {
  let target = try document(profile)
  guard FileManager.default.fileExists(atPath: target.path) else { return nil }
  do {
   // Synchronous persistence must not mistake cancellation of its caller's
   // unrelated async work for a damaged session. Only source import is cancellable.
   let value = try JSONDecoder().decode(SavedSession.self, from: Self.readFile(target, limit: 20 * 1024 * 1024, cancellable: false))
   try validate(value); return value
  } catch { throw SessionStorageFailure.unreadable }
 }
 func saveSession(_ session: SavedSession, profile: String) throws {
  let target = try document(profile)
  _ = try loadSession(profile: profile)
  try validate(session)
  let data = try JSONEncoder().encode(session)
  guard data.count <= 20 * 1024 * 1024 else { throw SessionStorageFailure.tooLarge }
  try writePrivateProfileData(data, to: target)
 }
 func loadClosedHistory(profile: String) throws -> ClosedTabHistory {
  let target = try document(profile, prefix: "closed-tabs")
  guard FileManager.default.fileExists(atPath: target.path) else { return .init() }
  do {
   let data = try Self.readFile(target, limit: 20 * 1024 * 1024, cancellable: false)
   let decoder = JSONDecoder()
   if let previous = try? decoder.decode([SavedTab].self, from: data) { return .init(tabs: previous) }
   return try decoder.decode(ClosedTabHistory.self, from: data)
  } catch { throw SessionStorageFailure.unreadable }
 }
 func saveClosedHistory(_ history: ClosedTabHistory, profile: String) throws {
  let target = try document(profile, prefix: "closed-tabs")
  _ = try loadClosedHistory(profile: profile)
  let encoder = JSONEncoder()
  let data = try history.importedIDs.isEmpty ? encoder.encode(history.tabs) : encoder.encode(history)
  guard data.count <= 20 * 1024 * 1024 else { throw SessionStorageFailure.tooLarge }
  try writePrivateProfileData(data, to: target)
 }
}

func writePrivateProfileData(_ data: Data, to target: URL) throws {
 let directory = target.deletingLastPathComponent()
 try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
 // Prepare and sync the private staging file before replacing the old record.
 let temporary = directory.appendingPathComponent(".profile-write-" + UUID().uuidString)
 let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
 guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
 let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
 defer { try? handle.close(); try? FileManager.default.removeItem(at: temporary) }
 guard fchmod(descriptor, mode_t(0o600)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
 try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
 guard Darwin.rename(temporary.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
