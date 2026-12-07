import Foundation
import CryptoKit

enum BookmarkExportFormat: String { case html, taiga }

enum BookmarkInterchange {
 static let maximumBytes = 20 * 1024 * 1024
 static func parse(_ data: Data, sourceID: String) throws -> BookmarkLibrary {
  guard data.count <= maximumBytes else { throw BookmarkLibraryFailure.tooLarge }
  if let native = try? JSONDecoder().decode(BookmarkLibrary.self, from: data) {
   try native.validate(); return native
  }
  let header = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
  if header.contains("netscape-bookmark-file-1") { return try parseHTML(data, sourceID: sourceID) }
  return try ChromiumBookmarkImport.parse(data, sourceID: sourceID)
 }
 static func export(_ library: BookmarkLibrary, format: BookmarkExportFormat, title: String) throws -> Data {
  try library.validate()
  let data: Data
  if format == .taiga {
   let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
   data = try encoder.encode(library)
  } else {
   var htmlLibrary = library
   var knownFolders = Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, $0) })
   for index in htmlLibrary.bookmarks.indices where htmlLibrary.bookmarks[index].folderID == nil && htmlLibrary.bookmarks[index].folder?.isEmpty == false {
    let migrated = try BookmarkLibrary.migratingLegacy([htmlLibrary.bookmarks[index]])
    htmlLibrary.bookmarks[index] = migrated.bookmarks[0]
    for folder in migrated.folders {
     if let existing = knownFolders[folder.id], existing != folder { throw BookmarkLibraryFailure.invalid("конфликт старой папки") }
     if knownFolders[folder.id] == nil { knownFolders[folder.id] = folder; htmlLibrary.folders.append(folder) }
    }
   }
   func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
     .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
   }
   let folders = Dictionary(grouping: htmlLibrary.folders, by: { $0.parentID ?? "" })
   let bookmarks = Dictionary(grouping: htmlLibrary.bookmarks, by: { $0.folderID ?? "" })
   var lines = ["<!DOCTYPE NETSCAPE-Bookmark-file-1>", "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">",
                "<TITLE>\(escaped(title))</TITLE>", "<H1>\(escaped(title))</H1>"]
   func write(_ parent: String) throws {
    try Task.checkCancellation()
    lines.append("<DL><p>")
    for folder in folders[parent] ?? [] {
     lines.append("<DT><H3>\(escaped(folder.title))</H3>"); try write(folder.id)
    }
    for item in bookmarks[parent] ?? [] { lines.append("<DT><A HREF=\"\(escaped(item.url))\">\(escaped(item.title))</A>") }
    lines.append("</DL><p>")
   }
   try write(""); data = Data((lines.joined(separator: "\n") + "\n").utf8)
  }
  guard data.count <= maximumBytes else { throw BookmarkLibraryFailure.tooLarge }
  return data
 }
 private static func parseHTML(_ data: Data, sourceID: String) throws -> BookmarkLibrary {
  guard !sourceID.isEmpty else { throw BookmarkLibraryFailure.invalid("неизвестный источник") }
  // Foundation's HTML repair supports ordinary Safari/Firefox/Chromium exports.
  // No external DTD, entity, stylesheet or other resource may be loaded.
  let document = try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
  guard let root = try document.nodes(forXPath: "(//*[local-name()='dl'])[1]").first as? XMLElement else {
   throw BookmarkLibraryFailure.invalid("в HTML нет списка закладок")
  }
  var library = BookmarkLibrary(bookmarks: [], folders: [])
  var occurrences: [String: Int] = [:], nodes = 0
  func tag(_ element: XMLElement) -> String { (element.localName ?? element.name ?? "").lowercased() }
  func identity(_ kind: String, _ parent: String?, _ value: String) -> String {
   let key = kind + "\0" + (parent ?? "") + "\0" + value
   let ordinal = occurrences[key, default: 0]; occurrences[key] = ordinal + 1
   let digest = SHA256.hash(data: Data((sourceID + "\0" + key + "\0" + String(ordinal)).utf8))
   return "html-" + digest.map { String(format: "%02x", $0) }.joined()
  }
  func walk(_ element: XMLElement, parent: String?, folders: Int, nesting: Int) throws {
   try Task.checkCancellation(); nodes += 1
   guard nodes <= 200_000, nesting <= 256 else { throw BookmarkLibraryFailure.tooDeep }
   let children = (element.children ?? []).compactMap { $0 as? XMLElement }
   var owner = parent, depth = folders
   if let heading = children.first(where: { tag($0) == "h3" }) {
    guard depth < 64 else { throw BookmarkLibraryFailure.tooDeep }
    let title = (heading.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let id = identity("folder", parent, title)
    library.folders.append(.init(id: id, title: title, parentID: parent)); owner = id; depth += 1
   }
   for child in children {
    if tag(child) == "a" {
     guard let url = child.attribute(forName: "href")?.stringValue, !url.isEmpty else { throw BookmarkLibraryFailure.invalid("повреждённый адрес в HTML") }
     let title = (child.stringValue ?? url).trimmingCharacters(in: .whitespacesAndNewlines)
     library.bookmarks.append(.init(id: identity("url", owner, url), title: title, url: url, folderID: owner))
    } else if ["dl", "dt", "dd", "p", "div"].contains(tag(child)) {
     try walk(child, parent: owner, folders: depth, nesting: nesting + 1)
    }
   }
  }
  try walk(root, parent: nil, folders: 0, nesting: 0)
  try library.validate(); return library
 }
}
