import SwiftUI

extension BrowserTabGroup {
 var tint: Color {
  switch color { case "green": .green; case "orange": .orange; case "purple": .purple; case "pink": .pink; case "gray": .gray; default: .blue }
 }
}

struct TabOverviewButton: View {
 @Bindable var model: BrowserModel
 let palette: BrowserPalette
 @Environment(\.colorSchemeContrast) private var contrast
 @State private var showing = false
 @State private var editOnOpen = false
 var body: some View {
  Button { editOnOpen = false; showing.toggle() } label: {
   Image(systemName: "square.stack").font(.system(size: 14))
    .foregroundStyle(model.tabGroups.first(where: { $0.id == model.activeGroup })?.tint ?? palette.symbols(contrast))
    .frame(width: 30, height: 28).contentShape(.rect)
    .background(palette.bar.color.opacity(palette.colored ? 1 : 0.82), in: .rect(cornerRadius: 8))
  }.buttonStyle(.plain).help("Вкладки и группы: \(model.activeGroupTitle)").accessibilityLabel("Вкладки и группы")
   .springPopover(isPresented: $showing, arrowEdge: .bottom) { TabOverviewView(model: model, editOnOpen: editOnOpen) { showing = false } }
   .onReceive(NotificationCenter.default.publisher(for: .taigaShowTabOverview)) { note in if (note.object as? BrowserModel) === model { editOnOpen = false; showing = true } }
   .onReceive(NotificationCenter.default.publisher(for: .taigaNewTabGroup)) { note in if (note.object as? BrowserModel) === model { editOnOpen = true; showing = true } }
 }
}

struct TabOverviewView: View {
 @Bindable var model: BrowserModel
 var editOnOpen = false
 let dismiss: () -> Void
 @State private var query = ""
 @State private var editing: BrowserTabGroup?
 @State private var title = ""
 @State private var color = "blue"
 @State private var error = ""
 @FocusState private var groupNameFocused: Bool
 private var visible: [BrowserTab] {
  query.isEmpty ? model.ordered : model.allOrdered.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.displayAddress.localizedCaseInsensitiveContains(query) }
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 12) {
   HStack {
    PanelHeading(title: "Вкладки и группы", symbol: "square.stack", color: .blue, compact: true)
    Spacer()
    Button { editing = BrowserTabGroup(); title = ""; color = "blue"; error = "" } label: { Image(systemName: "folder.badge.plus") }.buttonStyle(.plain).help("Создать группу")
   }
   PanelSearchField(title: "Найти вкладку", text: $query).accessibilityIdentifier("tabs.search")
   if editing != nil {
    VStack(alignment: .leading, spacing: 10) {
     TextField("Название группы", text: $title).textFieldStyle(.roundedBorder).focused($groupNameFocused).onSubmit(saveGroup)
     HStack(spacing: 8) {
      ForEach(BrowserTabGroup.colors, id: \.self) { value in
       Button { color = value } label: { Circle().fill(BrowserTabGroup(color: value).tint).frame(width: 19, height: 19).overlay { if color == value { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) } } }.buttonStyle(.plain).accessibilityLabel(colorName(value))
      }
      Spacer(); Button("Отмена") { editing = nil }; Button("Готово", action: saveGroup).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
     }
     if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
    }.padding(12).background(.quaternary, in: .rect(cornerRadius: 10))
   }
   HStack {
    SpringMenu(width: 298) { closeMenu in
     Button("Вкладки окна") { closeMenu(); model.selectTabGroup(nil); query = "" }
     ForEach(model.tabGroups) { group in Button { closeMenu(); model.selectTabGroup(group.id); query = "" } label: { Label(group.title, systemImage: group.id == model.activeGroup ? "checkmark.circle.fill" : "circle.fill") } }
    } label: { HStack { Text(model.activeGroupTitle).lineLimit(1); Image(systemName: "chevron.down").font(.caption) } }
    if let group = model.tabGroups.first(where: { $0.id == model.activeGroup }) {
     SpringMenu(width: 298) { closeMenu in
      Button("Изменить название и цвет…") { closeMenu(); editing = group; title = group.title; color = group.color; error = "" }
      Button("Сохранить вкладки в закладки") { closeMenu(); model.bookmarkOpenTabs() }
      Button("Удалить группу, сохранив вкладки") { closeMenu(); model.removeTabGroup(group.id) }
     } label: { Image(systemName: "ellipsis") }.fixedSize()
    }
   }
   ScrollView {
    LazyVStack(spacing: 2) {
     ForEach(visible) { tab in
      HStack(spacing: 8) {
       Button { model.select(tab.id); dismiss() } label: {
        HStack(spacing: 9) {
         TabFavicon(tab: tab, selected: tab.id == model.selected)
         VStack(alignment: .leading, spacing: 3) {
          Text(tab.title).font(.system(size: 12)).lineLimit(1)
          Text(tab.isNewTab ? "TAIGA" : (URL(string: tab.url)?.host ?? tab.displayAddress)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
         }
         Spacer(minLength: 0)
         if tab.pinned { Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(.secondary) }
         if !query.isEmpty, let group = model.tabGroups.first(where: { $0.id == tab.groupID }) { Circle().fill(group.tint).frame(width: 7, height: 7).help(group.title) }
        }.contentShape(.rect)
       }.buttonStyle(.plain)
       Button { model.close(tab.id) } label: { Image(systemName: "xmark").font(.system(size: 10)).frame(width: 24, height: 28) }.buttonStyle(.plain).help("Закрыть вкладку")
      }.padding(.horizontal, 9).padding(.vertical, 7).background(tab.id == model.selected ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
     }
     if visible.isEmpty { Text("Вкладки не найдены").font(.callout).foregroundStyle(.secondary).padding(.vertical, 20) }
    }
   }.frame(minHeight: 56, maxHeight: 380).padding(5).panelSurface(radius: 16)
   Divider()
   HStack {
    Button("Новая вкладка", systemImage: "plus") { model.newTab(); dismiss() }.buttonStyle(.glass)
    Spacer(); Text("\(model.tabs.count) всего").font(.caption).foregroundStyle(.secondary)
   }
  }.padding(16).frame(width: 390).panelBackground()
   .onAppear { if editOnOpen { editing = BrowserTabGroup(); title = ""; color = "blue"; groupNameFocused = true } }
   .onChange(of: editing?.id) { groupNameFocused = editing != nil }
 }
 private func saveGroup() {
  do {
   let id = editing.flatMap { item in model.tabGroups.contains(where: { $0.id == item.id }) ? item.id : nil }
   let group = try model.saveTabGroup(id: id, title: title, color: color)
   editing = nil; model.selectTabGroup(group.id)
  } catch { self.error = error.localizedDescription }
 }
 private func colorName(_ value: String) -> String { ["blue": "Синий", "green": "Зелёный", "orange": "Оранжевый", "purple": "Фиолетовый", "pink": "Розовый", "gray": "Серый"][value] ?? value }
}
