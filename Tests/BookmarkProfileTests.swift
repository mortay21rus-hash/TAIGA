import AppKit
@main struct BookmarkProfileTests {
 @MainActor static func main() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-bookmark-tests-" + UUID().uuidString), suite = "app.taiga.bookmark-tests." + UUID().uuidString
  setenv("TAIGA_DATA_DIR", root.path, 1); setenv("TAIGA_DEFAULTS_SUITE", suite, 1)
  defer { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let legacy = Bookmark(title: "Legacy personal", url: "https://legacy.example.test/")
  try JSONEncoder().encode([legacy]).write(to: root.appendingPathComponent("bookmarks.json"))
  let model = BrowserModel()
  check(model.bookmarks.contains(where: { $0.id == legacy.id }), "existing alpha bookmarks remain available in the personal profile")
  model.save(); model.switchProfile("work")
  check(!model.bookmarks.contains(where: { $0.id == legacy.id }), "personal bookmarks do not leak into the work or agent profile")
  model.bookmarkFolders = [.init(id: "work-folder", title: "Work folder")]
  let work = Bookmark(title: "Work only", url: "https://work.example.test/", folderID: "work-folder")
  model.bookmarks.append(work); model.save(); model.switchProfile("personal")
  check(model.bookmarks.contains(where: { $0.id == legacy.id }) && !model.bookmarks.contains(where: { $0.id == work.id }), "switching back restores only personal bookmark state")
  model.switchProfile("work")
  check(model.bookmarks.contains(where: { $0.id == work.id }) && model.bookmarkFolders.map(\.id) == ["work-folder"], "work bookmarks and folders survive independent profile round trips")
  let source = root.appendingPathComponent("Synthetic Bookmarks")
  try Data(#"{"roots":{"bookmark_bar":{"type":"folder","id":"1","name":"Импорт","children":[{"type":"folder","id":"2","name":"Пустая","children":[]},{"type":"url","id":"3","name":"Imported","url":"https://imported.test/"}]}}}"#.utf8).write(to: source)
  let preview = try await model.previewBookmarkImport(source)
  check(preview.addedBookmarks == 1 && preview.imported.folders.count == 2, "the native preview reports the complete hierarchy before mutation")
  let before = model.bookmarkLibrary
  check(!before.bookmarks.contains(where: { $0.url == "https://imported.test/" }), "preview does not import or navigate to a source bookmark")
  model.switchProfile("personal")
  do { try model.commitBookmarkImport(preview); preconditionFailure("old profile preview committed") } catch { print("PASS a changed profile rejects its old import preview") }
  model.switchProfile("work")
  try model.setBookmark(title: "Concurrent edit", url: "https://concurrent.test/")
  do { try model.commitBookmarkImport(preview); preconditionFailure("stale preview committed") } catch { print("PASS changed destination bookmarks require a new preview") }
  let fresh = try await model.previewBookmarkImport(source)
  try model.commitBookmarkImport(fresh)
  check(model.bookmarks.contains(where: { $0.id == work.id }) && model.bookmarks.filter { $0.url == "https://imported.test/" }.count == 1 && model.bookmarkFolders.count == 3, "reviewed import preserves existing native bookmarks and empty folders")
  let repeated = try await model.previewBookmarkImport(source)
  check(repeated.addedBookmarks == 0 && repeated.updatedBookmarks == 0, "a repeated preview reports no duplicate additions")
  try model.commitBookmarkImport(repeated)
  model.restore()
  check(model.bookmarkFolders.count == 3 && model.bookmarks.filter { $0.url == "https://imported.test/" }.count == 1, "a cold restore retains the imported hierarchy exactly once")
  let target = root.appendingPathComponent("bookmark-library-work.json"), good = try Data(contentsOf: root.appendingPathComponent("bookmark-library-work.json")), damaged = Data("broken".utf8)
  try damaged.write(to: target); model.restore()
  check(model.bookmarkStoreError != nil && model.bookmarks.isEmpty, "a broken profile document shows an explicit failure without leaking another profile")
  do { try model.setBookmark(title: "Must not save", url: "https://bad.test/"); preconditionFailure("corrupt store mutated") } catch { print("PASS unreadable bookmark storage blocks edits") }
  model.save()
  check(try Data(contentsOf: target) == damaged, "normal session saving cannot overwrite a damaged bookmark document")
  try good.write(to: target); model.restore()
  check(model.bookmarkStoreError == nil && model.bookmarkFolders.count == 3, "restoring a repaired library re-enables the original hierarchy")
  let parent = try model.setBookmarkFolder(title: "Личная папка", parentID: nil)
  let child = try model.setBookmarkFolder(title: "Вложенная", parentID: parent.id)
  try model.moveBookmark(work.id, folderID: child.id)
  check(model.bookmarkPath(model.bookmarks.first { $0.id == work.id }!) == ["Личная папка", "Вложенная"], "moving a bookmark updates its full native path")
  _ = try model.setBookmarkFolder(id: parent.id, title: "Переименована", parentID: nil)
  check(model.bookmarkPath(model.bookmarks.first { $0.id == work.id }!) == ["Переименована", "Вложенная"], "renaming an ancestor updates descendant breadcrumbs")
  let safe = model.bookmarkLibrary
  do { _ = try model.setBookmarkFolder(id: parent.id, title: "Cycle", parentID: child.id); preconditionFailure("folder cycle committed") } catch { print("PASS native folder moves reject cycles") }
  do { try model.moveBookmark(work.id, folderID: "missing"); preconditionFailure("unknown folder committed") } catch { print("PASS native bookmark moves reject unknown folders") }
  check(model.bookmarkLibrary == safe, "rejected folder edits leave the complete library untouched")
  try model.moveBookmark(work.id, folderID: nil)
  check(model.bookmarkPath(model.bookmarks.first { $0.id == work.id }!).isEmpty, "a bookmark can return to the unfiled root")
  let removedIndex = model.bookmarks.firstIndex { $0.id == work.id }!
  let removed = model.removeBookmark(work.id)!
  check(try model.restoreBookmark(removed, at: removedIndex, profile: "work"), "undo restores a deleted bookmark in its original position")
  check(model.bookmarks[removedIndex] == removed, "undo retains the bookmark identity and content")
  _ = model.removeBookmark(work.id)
  var concurrent = work; concurrent.title = "New imported title"
  model.bookmarks.append(concurrent)
  check(try !model.restoreBookmark(removed, at: removedIndex, profile: "work"), "undo does not duplicate a bookmark already restored by import")
  check(model.bookmarks.filter { $0.id == work.id } == [concurrent], "a concurrent import keeps its newer title when old deletion is undone")
  let afterImport = model.bookmarkLibrary
  do { _ = try model.restoreBookmark(removed, at: 0, profile: "personal"); preconditionFailure("cross-profile undo committed") } catch { print("PASS undo rejects a different originating profile") }
  let orphan = Bookmark(title: "Gone folder", url: "https://orphan.test/", folderID: "missing")
  do { _ = try model.restoreBookmark(orphan, at: 0, profile: "work"); preconditionFailure("orphan undo committed") } catch { print("PASS undo rejects a missing destination folder") }
  check(model.bookmarkLibrary == afterImport, "rejected undo leaves the complete bookmark library untouched")
  model.save(); model.restore()
  check(model.bookmarkStoreError == nil && model.bookmarks.filter { $0.id == work.id } == [concurrent], "undo after reimport leaves a valid library that survives cold restore")
 }
}
