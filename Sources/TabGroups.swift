import Foundation

extension BrowserModel {
 func toggleTabSound(_ id: String) {
  guard let tab = tabs.first(where: { $0.id == id }), !isTransitioning, !closing else { return }
  tab.muted.toggle()
  if tab.live { TAEngineSetAudioMuted(tab.id, tab.muted) }
  scheduleSave()
 }
 var activeGroupTitle: String { tabGroups.first(where: { $0.id == activeGroup })?.title ?? "Вкладки окна" }
 @discardableResult func saveTabGroup(id: String? = nil, title: String, color: String) throws -> BrowserTabGroup {
  guard !isTransitioning, !closing, sessionStoreError == nil else { throw BrowserFailure(message: "Сейчас нельзя изменить группы вкладок") }
  let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !name.isEmpty, name.count <= 80, BrowserTabGroup.colors.contains(color) else { throw BrowserFailure(message: "Укажи название до 80 символов и цвет группы") }
  var group = BrowserTabGroup(title: name, color: color)
  if let id {
   guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Группа уже удалена") }
   group.id = id; tabGroups[index] = group
  } else { tabGroups.append(group) }
  scheduleSave(); return group
 }
 func selectTabGroup(_ id: String?) {
  guard !isTransitioning, !closing, id == nil || tabGroups.contains(where: { $0.id == id }) else { return }
  activeGroup = id
  if let tab = tabs.filter({ !$0.pinned && $0.groupID == id }).max(by: { $0.lastUsed < $1.lastUsed }) { select(tab.id) }
  else { newTab() }
 }
 func moveTab(_ tabID: String, into groupID: String?) throws {
  guard !isTransitioning, !closing, sessionStoreError == nil,
        groupID == nil || tabGroups.contains(where: { $0.id == groupID }),
        let tab = tabs.first(where: { $0.id == tabID }), closeCoordinator.intents[tab.instance] == nil else { throw BrowserFailure(message: "Вкладка или группа недоступна") }
  tab.groupID = groupID
  if tab.id == selected && !tab.pinned { activeGroup = groupID; select(tab.id) }
  scheduleSave(); coordinator?.layout()
 }
 func removeTabGroup(_ id: String) {
  guard !isTransitioning, !closing, sessionStoreError == nil, tabGroups.contains(where: { $0.id == id }) else { return }
  for tab in tabs where tab.groupID == id { tab.groupID = nil }
  tabGroups.removeAll { $0.id == id }
  if activeGroup == id { activeGroup = nil }
  scheduleSave(); coordinator?.layout()
 }
 func closeOtherTabs(keeping id: String) {
  guard !isTransitioning, !closing, ordered.contains(where: { $0.id == id }) else { return }
  let closing = ordered.filter { $0.id != id && !$0.pinned }.map(\.id)
  select(id); for id in closing { close(id) }
 }
 func closeTabsToRight(of id: String) {
  let displayed = ordered
  guard let index = displayed.firstIndex(where: { $0.id == id }) else { return }
  for tab in displayed.dropFirst(index + 1) where !tab.pinned { close(tab.id) }
 }
 func bookmarkOpenTabs() {
  guard !isTransitioning, bookmarkStoreError == nil else { return }
  let pages = ordered.filter { URL(string: $0.url)?.scheme.map { ["http", "https", "file"].contains($0) } == true }
  guard !pages.isEmpty else { return }
  do {
   var library = bookmarkLibrary
   let folder = BookmarkFolder(title: activeGroup == nil ? "Вкладки " + Date.now.formatted(date: .abbreviated, time: .shortened) : activeGroupTitle)
   library.folders.append(folder)
   var addresses: Set<String> = []
   for page in pages where addresses.insert(page.url).inserted {
    var bookmark = Bookmark(title: page.title, url: page.url); bookmark.folderID = folder.id; library.bookmarks.append(bookmark)
   }
   try library.validate(); bookmarks = library.bookmarks; bookmarkFolders = library.folders
   scheduleSave(); status = "Вкладки сохранены в закладках: \(folder.title)"
  } catch { status = error.localizedDescription }
 }
}
