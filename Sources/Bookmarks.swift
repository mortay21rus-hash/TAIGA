import Foundation

extension BrowserModel {
 var bookmarkLibrary: BookmarkLibrary { .init(bookmarks: bookmarks, folders: bookmarkFolders) }
 func bookmarkPath(_ item: Bookmark) -> [String] { item.folderID.flatMap { bookmarkPaths[$0] } ?? item.folder ?? [] }
 func rebuildBookmarkPaths() {
  let byID = Dictionary(bookmarkFolders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  var result: [String: [String]] = [:]
  for folder in bookmarkFolders {
   var next: String? = folder.id, seen = Set<String>(), path: [String] = []
   while let id = next, let current = byID[id], seen.insert(id).inserted, seen.count <= 64 { path.append(current.title); next = current.parentID }
   result[folder.id] = path.reversed()
  }
  bookmarkPaths = result
 }
 func restoreBookmarks() {
  bookmarkStoreError = nil; lastSavedBookmarkLibrary = nil; pendingBookmarkImport = nil
  defer { restoreBookmarkFavicons() }
  do {
   let library = try BookmarkStore(directory: directory).load(profile: profile, defaults: Self.defaultBookmarks)
   bookmarks = library.bookmarks; bookmarkFolders = library.folders
   if FileManager.default.fileExists(atPath: directory.appendingPathComponent("bookmark-library-\(profile).json").path) { lastSavedBookmarkLibrary = library }
  } catch {
   bookmarks = []; bookmarkFolders = []; bookmarkStoreError = error.localizedDescription
   status = "Закладки не прочитаны: \(error.localizedDescription)"
  }
 }
 func ensureBookmarkEditing() throws {
  guard !isTransitioning else { throw BrowserFailure(message: "Дождись смены профиля") }
  if let error = bookmarkStoreError { throw BrowserFailure(message: "Хранилище закладок недоступно: \(error)") }
 }
 func previewBookmarkImport(_ source: URL) async throws -> BookmarkImportPreview {
  try ensureBookmarkEditing()
  let owner = profile, baseline = bookmarkLibrary
  let worker = Task.detached(priority: .userInitiated) {
   let library = try BookmarkStore.readImport(source)
   var favicons: [String: Data] = [:]
   let file = source.standardizedFileURL.resolvingSymlinksInPath()
   if file.lastPathComponent == "Bookmarks" {
    let cache = file.deletingLastPathComponent().appendingPathComponent("Favicons")
    favicons = (try? BookmarkFaviconStore.readSource(cache, addresses: library.bookmarks.map(\.url))) ?? [:]
   }
   return (library, favicons)
  }
  let (imported, favicons) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  try Task.checkCancellation()
  guard owner == profile, baseline == bookmarkLibrary else { throw BrowserFailure(message: "Профиль или закладки изменились. Открой предварительный просмотр ещё раз.") }
  return .init(source: source, profile: owner, baseline: baseline, imported: imported, favicons: favicons)
 }
 func commitBookmarkImport(_ preview: BookmarkImportPreview) throws {
  try ensureBookmarkEditing()
  guard preview.profile == profile, preview.baseline == bookmarkLibrary else { throw BrowserFailure(message: "Профиль или закладки изменились. Открой предварительный просмотр ещё раз.") }
  let library = try bookmarkLibrary.merging(preview.imported)
  try BookmarkStore(directory: directory).save(library, profile: profile)
  bookmarks = library.bookmarks; bookmarkFolders = library.folders; lastSavedBookmarkLibrary = library
  status = "Импортировано закладок: \(preview.imported.bookmarks.count), папок: \(preview.imported.folders.count)"
  if !preview.favicons.isEmpty {
   do { try applyBookmarkFavicons(preview.favicons) }
   catch { status += ". Не удалось сохранить значки закладок." }
  }
 }
 @discardableResult func setBookmarkFolder(id: String? = nil, title: String, parentID: String?) throws -> BookmarkFolder {
  try ensureBookmarkEditing()
  let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !title.isEmpty else { throw BrowserFailure(message: "Введи название папки") }
  var library = bookmarkLibrary
  var folder = BookmarkFolder(title: title, parentID: parentID)
  if let id {
   guard let index = library.folders.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Папка уже удалена") }
   folder.id = id; library.folders[index] = folder
  } else { library.folders.append(folder) }
  try library.validate()
  bookmarkFolders = library.folders; scheduleSave(); return folder
 }
 func moveBookmark(_ id: String, folderID: String?) throws {
  try ensureBookmarkEditing()
  guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Закладка уже удалена") }
  var library = bookmarkLibrary
  library.bookmarks[index].folderID = folderID; library.bookmarks[index].folder = nil
  try library.validate()
  bookmarks = library.bookmarks; scheduleSave()
 }
 static var defaultBookmarks: [Bookmark] {
  [Bookmark(title: "YouTube", url: "https://youtube.com"),
   Bookmark(title: "Яндекс", url: "https://ya.ru"),
   Bookmark(title: "Telegram", url: "https://web.telegram.org"),
   Bookmark(title: "ChatGPT", url: "https://chatgpt.com")]
 }
 @discardableResult func setBookmark(id: String? = nil, title: String, url: String) throws -> Bookmark {
  try ensureBookmarkEditing()
  guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BrowserFailure(message: "Введи адрес закладки") }
  let resolved = BrowserAddress.resolve(url)
  guard let scheme = resolved.scheme, ["http", "https", "file", "chrome", "chrome-extension", "about"].contains(scheme), !["http", "https"].contains(scheme) || resolved.host?.isEmpty == false else { throw BrowserFailure(message: "Проверь адрес закладки") }
  let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
  var item = Bookmark(title: name.isEmpty ? resolved.host ?? resolved.absoluteString : name, url: resolved.absoluteString)
  if let id {
   guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Закладка уже удалена") }
   item.id = id; item.folder = bookmarks[index].folder; item.folderID = bookmarks[index].folderID; bookmarks[index] = item
  } else { bookmarks.append(item) }
  scheduleSave(); return item
 }
 @discardableResult func removeBookmark(_ id: String) -> Bookmark? {
  guard !isTransitioning, bookmarkStoreError == nil, let index = bookmarks.firstIndex(where: { $0.id == id }) else { return nil }
  let item = bookmarks.remove(at: index); scheduleSave(); return item
 }
 @discardableResult func restoreBookmark(_ item: Bookmark, at index: Int, profile owner: String) throws -> Bool {
  try ensureBookmarkEditing()
  guard owner == profile else { throw BrowserFailure(message: "Профиль изменён") }
  // A repeated import may already have restored and edited this stable ID.
  // Keep that current record instead of inserting a duplicate or stale content.
  guard !bookmarks.contains(where: { $0.id == item.id }) else { return false }
  var library = bookmarkLibrary
  library.bookmarks.insert(item, at: max(0, min(index, library.bookmarks.count)))
  try library.validate()
  bookmarks = library.bookmarks; scheduleSave(); return true
 }
}
