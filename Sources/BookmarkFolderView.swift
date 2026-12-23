import SwiftUI

enum BookmarkScope: Hashable { case all, unfiled, folder(String) }
struct BookmarkFolderDraft: Identifiable {
 let id = UUID()
 let folder: BookmarkFolder?
 let parentID: String?
}
private struct BookmarkFolderNode: Identifiable {
 let folder: BookmarkFolder
 let children: [BookmarkFolderNode]?
 var id: String { folder.id }
}
struct BookmarkFolderSidebar: View {
 @Bindable var model: BrowserModel
 @Binding var selection: BookmarkScope
 @Binding var editing: BookmarkFolderDraft?
 @State private var openError = ""
 private func open(_ id: String, grouped: Bool) {
  do { _ = try model.openBookmarkFolder(id, grouped: grouped) }
  catch { openError = error.localizedDescription }
 }
 private var roots: [BookmarkFolderNode] {
  let grouped = Dictionary(grouping: model.bookmarkFolders, by: { $0.parentID ?? "" })
  func children(_ parent: String, depth: Int) -> [BookmarkFolderNode] {
   guard depth <= 64 else { return [] }
   return (grouped[parent] ?? []).map { folder in
    let nested = children(folder.id, depth: depth + 1)
    return .init(folder: folder, children: nested.isEmpty ? nil : nested)
   }
  }
  return children("", depth: 1)
 }
 var body: some View {
  List(selection: $selection) {
   Label("Все закладки", systemImage: "bookmark").tag(BookmarkScope.all)
   Label("Без папки", systemImage: "tray").tag(BookmarkScope.unfiled)
   OutlineGroup(roots, children: \.children) { node in
    Label(node.folder.title.isEmpty ? "Без названия" : node.folder.title, systemImage: "folder")
     .tag(BookmarkScope.folder(node.id))
     .contextMenu {
      Button("Открыть вкладками") { open(node.id, grouped: false) }
      Button("Открыть отдельной группой") { open(node.id, grouped: true) }
      Divider()
      Button("Новая вложенная папка…") { editing = .init(folder: nil, parentID: node.id) }
      Button("Переименовать…") { editing = .init(folder: node.folder, parentID: node.folder.parentID) }
     }
   }
  }.listStyle(.sidebar).scrollContentBackground(.hidden).accessibilityLabel("Папки закладок")
   .alert("Не удалось открыть папку", isPresented: Binding(get: { !openError.isEmpty }, set: { if !$0 { openError = "" } })) { Button("OK") { openError = "" } } message: { Text(openError) }
 }
}
struct BookmarkFolderEditor: View {
 @Bindable var model: BrowserModel
 let draft: BookmarkFolderDraft
 @Environment(\.dismiss) private var dismiss
 @State private var title: String
 @State private var error = ""
 @State private var dialogID = UUID()
 private let owner: String
 init(model: BrowserModel, draft: BookmarkFolderDraft) {
  self.model = model; self.draft = draft; owner = model.profile
  _title = State(initialValue: draft.folder?.title ?? "")
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 16) {
   PanelHeading(title: draft.folder == nil ? "Новая папка" : "Переименовать папку", symbol: "folder.fill", color: .blue, compact: true)
   TextField("Название папки", text: $title).textFieldStyle(.roundedBorder)
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   HStack {
    Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
    Button("Сохранить") {
     do {
      guard owner == model.profile else { throw BrowserFailure(message: "Профиль изменён") }
      try model.setBookmarkFolder(id: draft.folder?.id, title: title, parentID: draft.parentID); dismiss()
     } catch { self.error = error.localizedDescription }
    }.keyboardShortcut(.defaultAction)
   }
  }.padding(24).frame(width: 360).panelBackground()
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
