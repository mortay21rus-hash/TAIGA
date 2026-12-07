import Foundation

extension BrowserModel {
 func bookmarksInFolder(_ id: String, includingChildren: Bool = true) throws -> [Bookmark] {
  try ensureBookmarkEditing()
  guard bookmarkFolders.contains(where: { $0.id == id }) else { throw BrowserFailure(message: "Папка закладок не найдена") }
  var folders = Set([id])
  if includingChildren {
   let children = Dictionary(grouping: bookmarkFolders, by: { $0.parentID ?? "" })
   var pending = [id]
   while let next = pending.popLast() {
    for folder in children[next] ?? [] where folders.insert(folder.id).inserted { pending.append(folder.id) }
   }
  }
  return bookmarks.filter { $0.folderID.map(folders.contains) ?? false }
 }
 @discardableResult func openBookmarkFolder(_ id: String, grouped: Bool, includingChildren: Bool = true) throws -> [String: Any] {
  guard !isTransitioning, !closing, extensionsReady, sessionStoreError == nil else { throw BrowserFailure(message: "Дождись готовности профиля") }
  let entries = try bookmarksInFolder(id, includingChildren: includingChildren)
  guard !entries.isEmpty else { throw BrowserFailure(message: "В папке пока нет закладок") }
  guard entries.count <= 200 else { throw BrowserFailure(message: "В папке больше 200 ссылок. Открой одну из вложенных папок.") }
  var groupID = activeGroup
  if grouped {
   let title = bookmarkFolders.first(where: { $0.id == id })?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
   groupID = try saveTabGroup(title: title.isEmpty ? "Закладки" : String(title.prefix(80)), color: "blue").id
  }
  let opened = entries.map { item in
   let tab = BrowserTab(.init(id: UUID().uuidString, url: item.url, title: item.title, pinned: false))
   tab.groupID = groupID; return tab
  }
  // New background documents stay dormant until selected, including after restart.
  tabs.append(contentsOf: opened)
  if grouped, let first = opened.first { activeGroup = groupID; select(first.id); coordinator?.showBrowser() }
  scheduleSave(); coordinator?.layout()
  status = "Открыто закладок: \(opened.count)"
  return ["tabs": opened.map(\.id), "count": opened.count, "groupID": groupID ?? "", "lazy": true]
 }
}
