import AppKit
import SwiftUI

private enum BookmarkOrder: String, CaseIterable, Identifiable {
 case manual, title, url
 var id: Self { self }
 var label: String { switch self { case .manual: "Мой порядок"; case .title: "По названию"; case .url: "По адресу" } }
}

struct BookmarksView: View {
 @Bindable var model: BrowserModel
 @State private var query = ""
 @State private var foldersVisible = false
 @State private var order = BookmarkOrder.manual
 @State private var editing: Bookmark?
 @State private var adding = false
 @State private var scope = BookmarkScope.all
 @State private var folderDraft: BookmarkFolderDraft?
 @State private var removed: (item: Bookmark, index: Int, profile: String)?
 @State private var undoError: String?
 var folderID: String? { if case .folder(let id) = scope { id } else { nil } }
 var filtered: [Bookmark] {
  let items = model.bookmarks.filter { item in
   if !query.isEmpty { return (item.title + " " + item.url + " " + model.bookmarkPath(item).joined(separator: "/")).localizedCaseInsensitiveContains(query) }
   switch scope { case .all: return true; case .unfiled: return item.folderID == nil; case .folder(let id): return item.folderID == id }
  }
  guard order != .manual else { return items }
  return items.enumerated().sorted { left, right in
   let lhs = order == .title ? left.element.title : left.element.url
   let rhs = order == .title ? right.element.title : right.element.url
   let comparison = lhs.localizedStandardCompare(rhs)
   return comparison == .orderedSame ? left.offset < right.offset : comparison == .orderedAscending
  }.map(\.element)
 }
 @ViewBuilder private func favicon(_ item: Bookmark) -> some View {
  if let image = model.bookmarkFavicon(item.url) {
   Image(nsImage: image).resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
  } else { Image(systemName: "bookmark").foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true) }
 }
 func remove(_ item: Bookmark) {
  undoError = nil
  if let index = model.bookmarks.firstIndex(where: { $0.id == item.id }), let removedItem = model.removeBookmark(item.id) { removed = (removedItem, index, model.profile) }
 }
 private var folders: some View {
    VStack(spacing: 0) {
     HStack {
      Text("Папки").font(.headline)
      Spacer()
      Button { folderDraft = .init(folder: nil, parentID: folderID) } label: {
       Image(systemName: "folder.badge.plus").frame(width: 26, height: 24).contentShape(.rect)
      }.buttonStyle(.plain).help("Новая папка").accessibilityLabel("Новая папка закладок")
     }.padding(.horizontal, 15).frame(height: 50)
     BookmarkFolderSidebar(model: model, selection: $scope, editing: $folderDraft)
    }.padding(.bottom, 8).panelSurface()
 }
 var body: some View {
  let results = filtered
  VStack(spacing: 11) {
   HStack(spacing: 10) {
    PanelHeading(title: "Закладки", symbol: "star.fill", color: .orange, compact: true)
    Spacer(minLength: 0)
    Button("Папки", systemImage: "folder") { foldersVisible.toggle() }
     .labelStyle(.iconOnly).buttonStyle(.glass)
     .springPopover(isPresented: $foldersVisible) {
      folders.frame(width: 230, height: 330).padding(10).panelBackground()
       .onChange(of: scope) { foldersVisible = false }
       .onChange(of: folderDraft?.id) { foldersVisible = false }
     }
    Button("Добавить", systemImage: "plus") { adding = true }
     .labelStyle(.iconOnly).buttonStyle(.glassProminent).help("Добавить закладку")
     .motionTarget(.addBookmark).accessibilityIdentifier("bookmarks.add")
    LibraryCloseButton(model: model)
   }
   PanelSearchField(title: "Найти закладку", text: $query)
    .accessibilityIdentifier("bookmarks.search")
   VStack(spacing: 0) {
    HStack(spacing: 10) {
     Picker("Сортировка", selection: $order) { ForEach(BookmarkOrder.allCases) { value in Text(BrowserUI.string(value.label)).tag(value) } }
      .labelsHidden().fixedSize().help("Порядок отображения закладок")
     Spacer(minLength: 4)
     BookmarkImportButton(model: model)
     BookmarkExportButton(model: model).fixedSize()
    }.padding(.horizontal, 16).frame(height: 50)
    Divider().padding(.horizontal, 14)
    List {
     ForEach(results) { item in
      HStack(spacing: 12) {
       favicon(item).frame(width: 34, height: 34).background(.primary.opacity(0.06), in: .rect(cornerRadius: 10))
       VStack(alignment: .leading, spacing: 3) {
        Text(item.title.isEmpty ? item.url : item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
        Text(item.url).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        if !model.bookmarkPath(item).isEmpty { Text(model.bookmarkPath(item).joined(separator: " / ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
       }
       Spacer(minLength: 4)
       Button("Открыть") { model.newTab(item.url) }.buttonStyle(.glass)
       Button { editing = item } label: { Image(systemName: "pencil").frame(width: 21, height: 27).contentShape(.rect) }.buttonStyle(.plain).help("Изменить закладку").accessibilityLabel("Изменить \(item.title)")
       Button {
        remove(item)
       } label: { Image(systemName: "trash").frame(width: 21, height: 27).contentShape(.rect) }.buttonStyle(.plain).help("Удалить закладку").accessibilityLabel("Удалить \(item.title)")
      }.padding(.vertical, 7).contentShape(.rect).listRowBackground(Color.clear)
       .accessibilityActions {
        Button("Открыть") { model.newTab(item.url) }
        Button("Изменить") { editing = item }
        Button("Удалить") { remove(item) }
       }
       .contextMenu {
        Button("Открыть") { model.newTab(item.url) }
        Button("Открыть в инкогнито") { model.coordinator?.openPrivateURL(item.url) }
        Button("Скопировать адрес") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.url, forType: .string) }
        Button("Изменить…") { editing = item }
        Button("Удалить") { remove(item) }
       }
     }
     }.listStyle(.inset).scrollContentBackground(.hidden).overlay { if results.isEmpty { ContentUnavailableView(query.isEmpty ? "Нет закладок" : "Ничего не найдено", systemImage: "bookmark", description: Text(query.isEmpty ? "Добавь закладку в эту папку или выбери другую." : "Попробуй другое название, папку или адрес.")) } }
   }.padding(.bottom, 8).panelSurface()
   if let error = model.bookmarkStoreError { Text("Закладки недоступны: \(error)").font(.caption).foregroundStyle(.red).padding(.horizontal, 12) }
   if let undoError { Text(undoError).font(.caption).foregroundStyle(.red).padding(.horizontal, 12) }
   HStack {
    Text("\(model.profileTitle) · \(results.count) из \(model.bookmarks.count)").font(.caption).foregroundStyle(.secondary)
    Spacer()
    if let removed, removed.profile == model.profile {
     Text("Закладка удалена").font(.caption).foregroundStyle(.secondary)
     Button("Отменить") {
      do { try model.restoreBookmark(removed.item, at: removed.index, profile: removed.profile); self.removed = nil; undoError = nil }
      catch { undoError = error.localizedDescription }
     }.buttonStyle(.borderless).disabled(model.bookmarkStoreError != nil || model.isTransitioning)
    }
   }.padding(.horizontal, 8)
  }
   .springSheet(item: $editing) { item in BookmarkEditorView(model: model, item: item) }
   .springSheet(isPresented: $adding, from: .addBookmark) { BookmarkEditorView(model: model, item: nil, initialFolderID: folderID) }
   .springSheet(item: $folderDraft) { BookmarkFolderEditor(model: model, draft: $0) }
   .onChange(of: model.profile) { query = ""; scope = .all; order = .manual; removed = nil; undoError = nil; editing = nil; adding = false; folderDraft = nil }
 }
}
private struct BookmarkEditorView: View {
 @Bindable var model: BrowserModel
 let item: Bookmark?
 @Environment(\.dismiss) private var dismiss
 @State private var title: String
 @State private var url: String
 @State private var folderID: String
 @State private var error = ""
 @State private var dialogID = UUID()
 private let owner: String
 init(model: BrowserModel, item: Bookmark?, initialFolderID: String? = nil) {
  self.model = model; self.item = item; owner = model.profile
  _title = State(initialValue: item?.title ?? ""); _url = State(initialValue: item?.url ?? "")
  _folderID = State(initialValue: item?.folderID ?? initialFolderID ?? "")
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 16) {
   PanelHeading(title: item == nil ? "Новая закладка" : "Изменить закладку", symbol: "star.fill", color: .orange, compact: true)
   TextField("Название", text: $title).textFieldStyle(.roundedBorder)
   TextField("Адрес сайта", text: $url).textFieldStyle(.roundedBorder)
   Picker("Папка", selection: $folderID) {
    Text("Без папки").tag("")
    ForEach(model.bookmarkFolders) { folder in Text((model.bookmarkPaths[folder.id] ?? [folder.title]).joined(separator: " / ")).tag(folder.id) }
   }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   HStack {
    Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
    Button("Сохранить") {
     do {
      guard model.profile == owner else { throw BrowserFailure(message: "Профиль изменён") }
      guard folderID.isEmpty || model.bookmarkFolders.contains(where: { $0.id == folderID }) else { throw BrowserFailure(message: "Папка изменилась") }
      let saved = try model.setBookmark(id: item?.id, title: title, url: url)
      try model.moveBookmark(saved.id, folderID: folderID.isEmpty ? nil : folderID); dismiss()
     }
     catch { self.error = error.localizedDescription }
    }.keyboardShortcut(.defaultAction)
   }
  }.padding(24).frame(width: 420).panelBackground()
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
