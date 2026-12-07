import Foundation
import CryptoKit

struct Bookmark: Codable, Identifiable, Equatable, Sendable {
 var id = UUID().uuidString
 var title: String
 var url: String
 var folder: [String]? = nil
 var folderID: String? = nil
}
struct BookmarkFolder: Codable, Identifiable, Equatable, Sendable {
 var id = UUID().uuidString
 var title: String
 var parentID: String? = nil
}
enum BookmarkLibraryFailure: LocalizedError {
 case invalid(String), tooLarge, tooDeep
 var errorDescription: String? {
  switch self {
  case .invalid(let reason): "Не удалось прочитать закладки: \(reason)"
  case .tooLarge: "Файл закладок больше 20 МБ"
  case .tooDeep: "В закладках больше 64 уровней папок"
  }
 }
}
private func bookmarkDigest(_ text: String) -> String {
 SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}
struct BookmarkLibrary: Codable, Equatable, Sendable {
 var version = 1
 var bookmarks: [Bookmark]
 var folders: [BookmarkFolder]

 func validate() throws {
  guard version == 1 else { throw BookmarkLibraryFailure.invalid("неподдерживаемая версия хранилища") }
  var allIDs = Set<String>()
  for id in folders.map(\.id) + bookmarks.map(\.id) {
   guard !id.isEmpty, allIDs.insert(id).inserted else { throw BookmarkLibraryFailure.invalid("повторяющийся идентификатор") }
  }
  let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
  for item in folders {
   var seen = Set<String>(), next: String? = item.id
   while let id = next {
    guard seen.insert(id).inserted else { throw BookmarkLibraryFailure.invalid("замкнутый круг папок") }
    guard seen.count <= 64 else { throw BookmarkLibraryFailure.tooDeep }
    guard let folder = byID[id] else { throw BookmarkLibraryFailure.invalid("родительская папка отсутствует") }
    next = folder.parentID
   }
  }
  for item in bookmarks {
   guard !item.url.isEmpty else { throw BookmarkLibraryFailure.invalid("пустой адрес") }
   if let id = item.folderID, byID[id] == nil { throw BookmarkLibraryFailure.invalid("папка закладки отсутствует") }
  }
 }
 func path(for bookmark: Bookmark) -> [String] {
  guard let id = bookmark.folderID else { return bookmark.folder ?? [] }
  let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  var next: String? = id, seen = Set<String>(), result: [String] = []
  while let id = next, let folder = byID[id], seen.insert(id).inserted, seen.count <= 64 {
   result.append(folder.title); next = folder.parentID
  }
  return result.reversed()
 }
 func merging(_ imported: BookmarkLibrary) throws -> BookmarkLibrary {
  try validate(); try imported.validate()
  let bookmarkIDs = Set(imported.bookmarks.map(\.id)), folderIDs = Set(imported.folders.map(\.id))
  let aliases = legacyImportAliases(for: imported)
  let retainedBookmarks = bookmarks.filter { !bookmarkIDs.contains(aliases[$0.id] ?? $0.id) }.map { item in
   var item = item; item.folderID = item.folderID.map { aliases[$0] ?? $0 }; return item
  }
  let retainedFolders = folders.filter { !folderIDs.contains(aliases[$0.id] ?? $0.id) }.map { item in
   var item = item; item.parentID = item.parentID.map { aliases[$0] ?? $0 }; return item
  }
  let result = BookmarkLibrary(bookmarks: retainedBookmarks + imported.bookmarks,
                               folders: retainedFolders + imported.folders)
  try result.validate(); return result
 }
 func legacyImportAliases(for imported: BookmarkLibrary) -> [String: String] {
  let incoming = Set(imported.bookmarks.map(\.id) + imported.folders.map(\.id))
  var result: [String: String] = [:]
  for id in bookmarks.map(\.id) + folders.map(\.id) {
   let parts = id.split(separator: "-", omittingEmptySubsequences: false)
   guard parts.count == 3, parts[0] == "import", parts[1].count == 64, parts[2].count == 64,
         parts[1].allSatisfy({ "0123456789abcdef".contains($0) }),
         parts[2].allSatisfy({ "0123456789abcdef".contains($0) }) else { continue }
   let target = "import-guid-" + parts[2]
   if incoming.contains(target) { result[id] = target }
  }
  return result
 }
 static func migratingLegacy(_ bookmarks: [Bookmark]) throws -> BookmarkLibrary {
  var result = BookmarkLibrary(bookmarks: [], folders: [])
  var known = Set<String>()
  for var item in bookmarks {
   var prefix: [String] = [], parent: String?
   for name in item.folder ?? [] {
    prefix.append(name)
    let key = String(decoding: try JSONEncoder().encode(prefix), as: UTF8.self)
    let id = "legacy-folder-" + bookmarkDigest(key)
    if known.insert(id).inserted { result.folders.append(.init(id: id, title: name, parentID: parent)) }
    parent = id
   }
   item.folderID = parent; item.folder = nil; result.bookmarks.append(item)
  }
  try result.validate(); return result
 }
}
enum ChromiumBookmarkImport {
 static func parse(_ data: Data, sourceID: String) throws -> BookmarkLibrary {
  guard data.count <= 20*1024*1024 else { throw BookmarkLibraryFailure.tooLarge }
  guard !sourceID.isEmpty,
        let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let roots = document["roots"] as? [String: Any], !roots.isEmpty
  else { throw BookmarkLibraryFailure.invalid("нужен файл Bookmarks исходного браузера") }
  let prefix = "import-" + bookmarkDigest(sourceID) + "-"
  var result = BookmarkLibrary(bookmarks: [], folders: []), identities = Set<String>()
  func walk(_ value: Any, parent: String?, location: [String], depth: Int) throws {
   guard depth <= 64 else { throw BookmarkLibraryFailure.tooDeep }
   guard let node = value as? [String: Any], let type = node["type"] as? String, let title = node["name"] as? String
   else { throw BookmarkLibraryFailure.invalid("неполная запись") }
   let identity: String
   if let guid = node["guid"] as? String, !guid.isEmpty { identity = "guid:" + guid }
   else if let id = node["id"] as? String, !id.isEmpty { identity = "id:" + id }
   else { identity = "position:" + String(decoding: try JSONEncoder().encode(location), as: UTF8.self) }
   // Chromium GUIDs identify records across copied exports. Local numeric IDs
   // and position fallbacks still belong to the selected source file.
   let globalGUID = (node["guid"] as? String).flatMap { UUID(uuidString: $0) } != nil
   let id = (globalGUID ? "import-guid-" : prefix) + bookmarkDigest(identity)
   guard identities.insert(id).inserted else { throw BookmarkLibraryFailure.invalid("повторяющийся идентификатор источника") }
   switch type {
   case "folder":
    guard let children = node["children"] as? [Any] else { throw BookmarkLibraryFailure.invalid("повреждённая папка") }
    result.folders.append(.init(id: id, title: title, parentID: parent))
    for (index, child) in children.enumerated() { try walk(child, parent: id, location: location + [String(index)], depth: depth + 1) }
   case "url":
    guard let url = node["url"] as? String, !url.isEmpty else { throw BookmarkLibraryFailure.invalid("повреждённый адрес") }
    result.bookmarks.append(.init(id: id, title: title, url: url, folderID: parent))
   default: throw BookmarkLibraryFailure.invalid("неизвестный тип записи")
   }
  }
  let preferred = ["bookmark_bar", "other", "synced"]
  let ordered = preferred.filter { roots[$0] != nil } + roots.keys.filter { !preferred.contains($0) }.sorted()
  for key in ordered { try walk(roots[key]!, parent: nil, location: [key], depth: 1) }
  try result.validate(); return result
 }
}
