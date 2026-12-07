import Foundation

@main struct BookmarkLibraryTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  func rejected(_ name: String, _ body: () throws -> Void) {
   do { try body(); preconditionFailure(name) } catch { print("PASS \(name)") }
  }
  let source = Data(#"""
  {"roots":{"bookmark_bar":{"type":"folder","id":"1","name":"Панель","children":[
   {"type":"folder","id":"2","name":"Работа","children":[
    {"type":"url","id":"3","name":"Мозаика 💙","url":"https://example.test/a?q=one%20two#here"},
    {"type":"folder","id":"4","name":"Пустая","children":[]}]},
   {"type":"folder","id":"5","name":"Работа","children":[
    {"type":"url","id":"6","name":"Дубль","url":"https://example.test/a?q=one%20two#here"}]},
   {"type":"url","id":"7","name":"Локальный","url":"file:///tmp/%D1%84%D0%B0%D0%B9%D0%BB.html"}]},
   "other":{"type":"folder","id":"8","name":"Другие","children":[]}}}
  """#.utf8)
  let imported = try ChromiumBookmarkImport.parse(source, sourceID: "synthetic-profile")
  check(imported.bookmarks.count == 3 && imported.folders.count == 5, "nested and empty Chromium folders survive import")
  check(imported.folders.map(\.title) == ["Панель", "Работа", "Пустая", "Работа", "Другие"], "root and sibling ordering survive import")
  check(imported.bookmarks[0].title == "Мозаика 💙" && imported.bookmarks[0].url == "https://example.test/a?q=one%20two#here", "Unicode titles and exact URL bytes survive import")
  check(imported.bookmarks[0].folderID != imported.bookmarks[1].folderID && imported.bookmarks[0].url == imported.bookmarks[1].url, "same-name folders and duplicate URLs retain distinct identities")
  check(imported.path(for: imported.bookmarks[0]) == ["Панель", "Работа"], "imported bookmarks resolve the complete ancestor path")
  let again = try ChromiumBookmarkImport.parse(source, sourceID: "synthetic-profile")
  check(again == imported, "repeated parsing uses stable source identities")
  let another = try ChromiumBookmarkImport.parse(source, sourceID: "different-profile")
  check(Set(another.bookmarks.map(\.id)).isDisjoint(with: imported.bookmarks.map(\.id)), "separate source profiles never collide")
  let native = Bookmark(id: "native", title: "My existing site", url: "https://native.test/")
  let initial = BookmarkLibrary(bookmarks: [native], folders: [])
  let merged = try initial.merging(imported)
  let repeated = try merged.merging(again)
  check(merged == repeated && repeated.bookmarks.first == native && repeated.bookmarks.count == 4, "reimport is idempotent and retains native bookmarks")
  var changed = again; changed.bookmarks[0].title = "Новое название"
  let updated = try repeated.merging(changed)
  check(updated.bookmarks.count == 4 && updated.bookmarks.contains(where: { $0.id == changed.bookmarks[0].id && $0.title == "Новое название" }), "reimport updates a known bookmark instead of duplicating it")
  let oldJSON = Data(#"[{"id":"old","title":"Old","url":"https://old.test/","folder":["Работа","Проекты"]} ,{"id":"root","title":"Root","url":"https://root.test/"}]"#.utf8)
  let legacy = try JSONDecoder().decode([Bookmark].self, from: oldJSON)
  let migrated = try BookmarkLibrary.migratingLegacy(legacy)
  check(migrated.folders.count == 2 && migrated.bookmarks.map(\.id) == ["old", "root"] && migrated.path(for: migrated.bookmarks[0]) == ["Работа", "Проекты"], "legacy flat JSON migrates its paths without losing identities")
  let encoded = try JSONEncoder().encode(updated)
  check(try JSONDecoder().decode(BookmarkLibrary.self, from: encoded) == updated, "the entire hierarchy round-trips in one document")
  rejected("orphan folder references are rejected before mutation") { try BookmarkLibrary(bookmarks: [], folders: [.init(id: "a", title: "A", parentID: "missing")]).validate() }
  rejected("folder cycles are rejected before mutation") { try BookmarkLibrary(bookmarks: [], folders: [.init(id: "a", title: "A", parentID: "b"), .init(id: "b", title: "B", parentID: "a")]).validate() }
  rejected("orphan bookmark references are rejected before mutation") { try BookmarkLibrary(bookmarks: [.init(title: "A", url: "https://a.test/", folderID: "missing")], folders: []).validate() }
  rejected("duplicate bookmark identities are rejected before mutation") { try BookmarkLibrary(bookmarks: [native, native], folders: []).validate() }
  rejected("malformed input is rejected instead of becoming an empty import") { _ = try ChromiumBookmarkImport.parse(Data(#"{"roots":{"bookmark_bar":{"type":"folder","name":"A","children":"bad"}}}"#.utf8), sourceID: "x") }
  rejected("a malformed URL entry aborts the whole import") { _ = try ChromiumBookmarkImport.parse(Data(#"{"roots":{"bookmark_bar":{"type":"folder","name":"A","children":[{"type":"url","name":"Bad","url":17}]}}}"#.utf8), sourceID: "x") }
  rejected("duplicate source node identities are rejected") { _ = try ChromiumBookmarkImport.parse(Data(#"{"roots":{"bookmark_bar":{"type":"folder","id":"1","name":"A","children":[{"type":"url","id":"1","name":"Bad","url":"https://a.test"}]}}}"#.utf8), sourceID: "x") }
  var node: [String: Any] = ["type": "folder", "name": "Bottom", "children": []]
  for _ in 0..<65 { node = ["type": "folder", "name": "Deep", "children": [node]] }
  rejected("excessive nesting fails within a fixed depth bound") { _ = try ChromiumBookmarkImport.parse(try JSONSerialization.data(withJSONObject: ["roots": ["bookmark_bar": node]]), sourceID: "x") }
  rejected("oversized input fails before JSON allocation") { _ = try ChromiumBookmarkImport.parse(Data(repeating: 32, count: 20*1024*1024+1), sourceID: "x") }
  var unsupported = initial; unsupported.version = 2
  rejected("unsupported future document versions cannot be overwritten as current data") { try unsupported.validate() }
 }
}
