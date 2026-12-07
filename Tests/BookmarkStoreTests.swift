import Foundation

@main struct BookmarkStoreTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  func rejected(_ name: String, _ body: () throws -> Void) { do { try body(); preconditionFailure(name) } catch { print("PASS \(name)") } }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-bookmark-store-" + UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let legacy = [Bookmark(id: "legacy", title: "Old", url: "https://old.test/", folder: ["Работа"])]
  let oldData = try JSONEncoder().encode(legacy)
  try oldData.write(to: root.appendingPathComponent("bookmarks.json"))
  let store = BookmarkStore(directory: root)
  let personal = try store.load(profile: "personal", defaults: [])
  check(personal.bookmarks.map(\.id) == ["legacy"] && personal.folders.count == 1, "personal legacy bookmarks are migrated with their folder path")
  check(try store.load(profile: "work", defaults: []).bookmarks.isEmpty, "legacy personal bookmarks never leak into another profile")
  try store.save(personal, profile: "personal")
  check(try Data(contentsOf: root.appendingPathComponent("bookmarks.json")) == oldData, "saving the atomic library leaves the legacy backup intact")
  let attrs = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("bookmark-library-personal.json").path)
  check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "the complete library has private file permissions")
  let work = BookmarkLibrary(bookmarks: [.init(id: "w", title: "Work", url: "https://work.test/", folderID: "f")], folders: [.init(id: "f", title: "Work")])
  try store.save(work, profile: "work")
  check(try store.load(profile: "personal", defaults: []) == personal && store.load(profile: "work", defaults: []) == work, "independent profiles retain their complete hierarchy")
  let bad = Data("broken document".utf8), target = root.appendingPathComponent("bookmark-library-personal.json")
  try bad.write(to: target)
  rejected("a corrupt current-format document cannot silently fall back to old data") { _ = try store.load(profile: "personal", defaults: legacy) }
  rejected("saving refuses to overwrite a corrupt current-format document") { try store.save(personal, profile: "personal") }
  check(try Data(contentsOf: target) == bad, "a failed save leaves the damaged file available for recovery")
  rejected("profile strings cannot escape the data directory") { try store.save(work, profile: "../elsewhere") }
  var changed = work; changed.folders[0].title = "Renamed"; changed.bookmarks[0].title = "Changed"
  let preview = BookmarkImportPreview(source: root.appendingPathComponent("Bookmarks"), profile: "work", baseline: work, imported: changed)
  check(preview.addedFolders == 0 && preview.updatedFolders == 1 && preview.addedBookmarks == 0 && preview.updatedBookmarks == 1, "the preview explicitly reports overwritten folder names as well as changed bookmarks")
  changed.folders.append(.init(id: "new", title: "Empty"))
  let added = BookmarkImportPreview(source: root.appendingPathComponent("Bookmarks"), profile: "work", baseline: work, imported: changed)
  check(added.addedFolders == 1 && added.updatedFolders == 1, "the preview distinguishes new empty folders from renamed existing folders")
 }
}
