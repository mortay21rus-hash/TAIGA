import Foundation

struct BookmarkStore: Sendable {
 let directory: URL
 private func document(_ profile: String) throws -> URL {
  guard ["personal", "work", "agent"].contains(profile) else { throw BookmarkLibraryFailure.invalid("неизвестный профиль") }
  return directory.appendingPathComponent("bookmark-library-\(profile).json")
 }
 func load(profile: String, defaults: [Bookmark]) throws -> BookmarkLibrary {
  let file = try document(profile)
  if FileManager.default.fileExists(atPath: file.path) {
   let value = try JSONDecoder().decode(BookmarkLibrary.self, from: Data(contentsOf: file))
   try value.validate(); return value
  }
  let legacy = directory.appendingPathComponent("bookmarks-\(profile).json")
  let shared = directory.appendingPathComponent("bookmarks.json")
  let source = FileManager.default.fileExists(atPath: legacy.path) ? legacy : profile == "personal" && FileManager.default.fileExists(atPath: shared.path) ? shared : nil
  if let source {
   return try .migratingLegacy(JSONDecoder().decode([Bookmark].self, from: Data(contentsOf: source)))
  }
  return try .migratingLegacy(defaults)
 }
 func save(_ library: BookmarkLibrary, profile: String) throws {
  let file = try document(profile)
  try library.validate()
  // Refuse to replace a malformed/future document even if it became unreadable
  // after the browser loaded it. Keep the source available for recovery.
  _ = try load(profile: profile, defaults: [])
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  try JSONEncoder().encode(library).write(to: file, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
 }
 static func readImport(_ source: URL) throws -> BookmarkLibrary {
  guard source.isFileURL else { throw BookmarkLibraryFailure.invalid("нужен локальный файл") }
  let file = source.standardizedFileURL.resolvingSymlinksInPath()
  let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
  guard values.isRegularFile == true else { throw BookmarkLibraryFailure.invalid("нужен обычный файл") }
  let limit = 20*1024*1024
  if let size = values.fileSize, size > limit { throw BookmarkLibraryFailure.tooLarge }
  let handle = try FileHandle(forReadingFrom: file)
  defer { try? handle.close() }
  var data = Data()
  while data.count <= limit {
   try Task.checkCancellation()
   guard let chunk = try handle.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty else { break }
   data.append(chunk)
  }
  try Task.checkCancellation()
  return try BookmarkInterchange.parse(data, sourceID: file.path)
 }
}
struct BookmarkImportPreview: Identifiable, Sendable {
 let id = UUID()
 let source: URL
 let profile: String
 let baseline: BookmarkLibrary
 let imported: BookmarkLibrary
 let favicons: [String: Data]
 private let aliases: [String: String]
 init(source: URL, profile: String, baseline: BookmarkLibrary, imported: BookmarkLibrary, favicons: [String: Data] = [:]) {
  self.source = source; self.profile = profile; self.baseline = baseline; self.imported = imported
  self.favicons = favicons
  aliases = baseline.legacyImportAliases(for: imported)
 }
 var addedBookmarks: Int { let ids = Set(baseline.bookmarks.map { aliases[$0.id] ?? $0.id }); return imported.bookmarks.filter { !ids.contains($0.id) }.count }
 var updatedBookmarks: Int {
  let old = Dictionary(grouping: baseline.bookmarks, by: { aliases[$0.id] ?? $0.id })
  return imported.bookmarks.filter { item in old[item.id]?.contains(where: { previous in
   var previous = previous; previous.id = item.id
   previous.folderID = previous.folderID.map { aliases[$0] ?? $0 }; return previous != item
  }) ?? false }.count
 }
 var addedFolders: Int { let ids = Set(baseline.folders.map { aliases[$0.id] ?? $0.id }); return imported.folders.filter { !ids.contains($0.id) }.count }
 var updatedFolders: Int {
  let old = Dictionary(grouping: baseline.folders, by: { aliases[$0.id] ?? $0.id })
  return imported.folders.filter { item in old[item.id]?.contains(where: { previous in
   var previous = previous; previous.id = item.id
   previous.parentID = previous.parentID.map { aliases[$0] ?? $0 }; return previous != item
  }) ?? false }.count
 }
 var duplicateBookmarks: Int {
  let ids = Set(imported.bookmarks.map(\.id))
  let matches = baseline.bookmarks.map { aliases[$0.id] ?? $0.id }.filter { ids.contains($0) }
  return matches.count - Set(matches).count
 }
 var duplicateFolders: Int {
  let ids = Set(imported.folders.map(\.id))
  let matches = baseline.folders.map { aliases[$0.id] ?? $0.id }.filter { ids.contains($0) }
  return matches.count - Set(matches).count
 }
}
