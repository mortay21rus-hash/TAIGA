import Foundation

@main struct BookmarkInterchangeTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let library = BookmarkLibrary(bookmarks: [
   .init(id: "b1", title: "Поиск & <текст> \"кавычки\"", url: "https://example.org/?a=1&b=2", folderID: "f1"),
   .init(id: "b2", title: "Главная", url: "https://example.net/"),
   .init(id: "b3", title: "Повтор", url: "https://example.org/?a=1&b=2", folderID: "f1")
  ], folders: [.init(id: "f1", title: "Работа & дом"), .init(id: "f2", title: "Пустая", parentID: "f1")])
  let html = try BookmarkInterchange.export(library, format: .html, title: "TAIGA")
  let imported = try BookmarkInterchange.parse(html, sourceID: "/owned/bookmarks.html")
  check(imported.bookmarks.count == 3 && imported.folders.count == 2, "HTML retains duplicate links and empty folders")
  let expected = library.bookmarks.map { [$0.title, $0.url] + library.path(for: $0) }.sorted { $0.joined() < $1.joined() }
  let actual = imported.bookmarks.map { [$0.title, $0.url] + imported.path(for: $0) }.sorted { $0.joined() < $1.joined() }
  check(actual == expected, "HTML round-trip keeps non-ASCII titles, escaped links and folder paths")
  check(try BookmarkInterchange.parse(html, sourceID: "/owned/bookmarks.html") == imported, "reimporting the same HTML preserves stable identities")
  var changed = String(decoding: html, as: UTF8.self)
  if let range = changed.range(of: "<DL><p>") { changed.replaceSubrange(range, with: "<DL><p><DT><A HREF=\"https://added.example/\">Added</A>") }
  let inserted = try BookmarkInterchange.parse(Data(changed.utf8), sourceID: "/owned/bookmarks.html")
  check(imported.bookmarks.allSatisfy { item in inserted.bookmarks.contains(where: { $0.id == item.id && $0.url == item.url }) }, "inserting an HTML row does not overwrite another imported bookmark")
  let copy = try BookmarkInterchange.export(library, format: .taiga, title: "TAIGA")
  check(try BookmarkInterchange.parse(copy, sourceID: "/owned/copy.json") == library, "TAIGA copy retains the exact library and record identifiers")
  let legacy = BookmarkLibrary(bookmarks: [.init(title: "Legacy", url: "https://legacy.example/", folder: ["Старая папка"])], folders: [])
  let legacyHTML = try BookmarkInterchange.export(legacy, format: .html, title: "TAIGA")
  let legacyImport = try BookmarkInterchange.parse(legacyHTML, sourceID: "/owned/legacy.html")
  check(legacyImport.path(for: legacyImport.bookmarks[0]) == ["Старая папка"], "HTML export retains old-format folder paths")
  let corrupt = BookmarkLibrary(bookmarks: [], folders: [.init(id: "loop", title: "Loop", parentID: "loop")])
  var rejected = false
  do { _ = try BookmarkInterchange.export(corrupt, format: .html, title: "TAIGA") } catch { rejected = true }
  check(rejected, "invalid folder cycles never produce an incomplete export")
 }
}
