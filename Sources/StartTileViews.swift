import SwiftUI
import AppKit

struct StartTileGrid: View {
 let model: BrowserModel
 @State private var editor: Editor?
 @State private var error = ""
 private struct Editor: Identifiable {
  let id = UUID()
  let tile: StartTile?
  let revision: UUID
 }

 var body: some View {
  let tiles = model.displayedStartTiles
  GlassEffectContainer(spacing: 0) { tilesGrid(tiles) }
  .environment(\.colorScheme, model.startPageDarkInk ? .light : .dark)
  .frame(maxWidth: 750)
  .springSheet(item: $editor) { selection in
   StartTileEditor(tile: selection.tile) { title, url in
    guard model.sessionImportRevision == selection.revision else { throw BrowserFailure(message: "Профиль изменился.") }
    try model.editStartTile(id: selection.tile?.id, title: title, url: url)
   }
  }
  .onChange(of: model.profile) { editor = nil; error = "" }
  .alert("Плитки новой вкладки", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
   Button("OK") { error = "" }
  } message: { Text(error) }
 }

 private func tilesGrid(_ tiles: [StartTile]) -> some View {
  LazyVGrid(columns: [GridItem(.adaptive(minimum: 125, maximum: 165), spacing: 12)], spacing: 12) {
   ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
    Button { model.navigate(tile.url) } label: {
     tileLabel(tile.title) {
      if let data = tile.favicon, let image = NSImage(data: data) {
       Image(nsImage: image).resizable().interpolation(.high).scaledToFit().frame(width: 27, height: 27)
      } else { Text(String(tile.title.prefix(1))).font(.system(size: 24, weight: .semibold)) }
     }
     .overlay(alignment: .topTrailing) {
      if tile.pinned {
       Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary).padding(9).accessibilityHidden(true)
      }
     }
    }
    .buttonStyle(.plain).startGlass(model, in: .rect(cornerRadius: 18), interactive: true)
    .accessibilityLabel(tile.title).accessibilityHint(tile.pinned ? "Закреплено" : "")
    .help(tile.url)
    .contextMenu {
     if model.startTileStoreError == nil {
      Button("Изменить…") { editor = Editor(tile: tile, revision: model.sessionImportRevision) }
      Button(tile.pinned ? "Открепить" : "Закрепить") { apply { try model.arrangeStartTile(tile.id, pinned: !tile.pinned) } }
      Button("Сдвинуть влево") { apply { try model.arrangeStartTile(tile.id, offset: -1) } }.disabled(index == 0)
      Button("Сдвинуть вправо") { apply { try model.arrangeStartTile(tile.id, offset: 1) } }.disabled(index == tiles.count - 1)
      Divider()
      Button("Удалить плитку", role: .destructive) { apply { try model.arrangeStartTile(tile.id) } }
     }
    }
   }
   if tiles.count < StartTile.limit, model.startTileStoreError == nil {
    Button { editor = Editor(tile: nil, revision: model.sessionImportRevision) } label: {
     tileLabel("Добавить сайт") { Image(systemName: "plus").font(.system(size: 22, weight: .medium)) }
    }.buttonStyle(.plain).startGlass(model, in: .rect(cornerRadius: 18), interactive: true)
   }
  }
 }

 private func tileLabel<Icon: View>(_ title: String, @ViewBuilder icon: () -> Icon) -> some View {
  VStack(spacing: 11) {
   icon().frame(height: 30).accessibilityHidden(true)
   Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
  }.frame(maxWidth: .infinity).frame(height: 91)
   .foregroundStyle(model.startPageDarkInk ? Color.black : Color.white)
   .contentShape(.rect(cornerRadius: 18))
 }
 private func apply(_ change: () throws -> Void) {
  do { try change() } catch { self.error = error.localizedDescription }
 }
}

private struct StartTileEditor: View {
 @Environment(\.dismiss) private var dismiss
 @State private var title: String
 @State private var url: String
 @State private var error = ""
 @FocusState private var addressFocused: Bool
 let tile: StartTile?
 let save: (String, String) throws -> Void

 init(tile: StartTile?, save: @escaping (String, String) throws -> Void) {
  self.tile = tile; self.save = save
  _title = State(initialValue: tile?.title ?? ""); _url = State(initialValue: tile?.url ?? "")
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 14) {
   PanelHeading(title: tile == nil ? "Добавить сайт" : "Изменить плитку", symbol: "square.grid.2x2.fill", color: .indigo, compact: true)
   TextField("Адрес сайта", text: $url).focused($addressFocused)
   TextField("Подпись", text: $title)
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   HStack {
    Spacer()
    Button("Отмена", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
    Button("Сохранить") {
     do { try save(title, url); dismiss() } catch { self.error = error.localizedDescription }
    }.keyboardShortcut(.defaultAction).disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
   }
  }.padding(20).frame(width: 420).panelBackground().onAppear { addressFocused = true }
 }
}

struct StartTileImportButton: View {
 let model: BrowserModel
 @State private var preview: StartTilePreview?
 @State private var task: Task<Void, Never>?
 @State private var error = ""

 var body: some View {
  HStack {
   if task != nil {
    ProgressView().controlSize(.small)
    Text("Читаю плитки…").font(.caption)
    Button("Отмена") { cancel() }
   } else {
    Button("Плитки новой вкладки…", systemImage: "square.grid.2x2", action: chooseFile)
    .disabled(model.startTileStoreError != nil)
   }
  }
  .onChange(of: model.profile) { cancel(); preview = nil }
  .onDisappear { cancel() }
  .springSheet(item: $preview) { reviewed in
   VStack(alignment: .leading, spacing: 12) {
    PanelHeading(title: "Перенос плиток новой вкладки", symbol: "square.grid.2x2.fill", color: .indigo, compact: true)
    Text("Текущий список быстрого доступа в этом профиле будет заменён.")
    List(reviewed.snapshot.tiles) { tile in
     HStack {
      Image(systemName: tile.pinned ? "pin.fill" : "globe").foregroundStyle(.secondary).frame(width: 18)
      VStack(alignment: .leading) {
       Text(tile.title)
       Text(tile.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
     }
    }.frame(height: min(280, CGFloat(reviewed.snapshot.tiles.count) * 40))
    if reviewed.snapshot.skipped > 0 {
     Text("Пропущено неподдерживаемых элементов: \(reviewed.snapshot.skipped).").font(.caption).foregroundStyle(.secondary)
    }
    HStack {
     Spacer()
     Button("Отмена", role: .cancel) { preview = nil }.keyboardShortcut(.cancelAction)
     Button("Перенести \(reviewed.snapshot.tiles.count)") {
      do { try model.commitStartTileImport(reviewed); preview = nil }
      catch { preview = nil; self.error = error.localizedDescription }
     }.keyboardShortcut(.defaultAction)
    }
   }.padding(20).frame(width: 480).panelBackground()
  }
  .alert("Перенос плиток", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
   Button("OK") { error = "" }
  } message: { Text(error) }
 }

 private func cancel() { task?.cancel(); task = nil }
 private func prepare(_ source: URL) {
  cancel()
  task = Task {
   do { preview = try await model.previewStartTileImport(source) }
   catch is CancellationError {}
   catch { self.error = error.localizedDescription }
   if !Task.isCancelled { task = nil }
  }
 }
 private func chooseFile() {
  model.chooseImportSource("Выберите файл плиток Tablo.", action: prepare)
 }
}
