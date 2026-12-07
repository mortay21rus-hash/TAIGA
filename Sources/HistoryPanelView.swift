import AppKit
import SwiftUI

struct HistoryPanelPresentation: ViewModifier {
 @Bindable var model: BrowserModel
 let enabled: Bool
 @ViewBuilder func body(content: Content) -> some View {
  if enabled { content.popover(isPresented: $model.historyPopoverOpen, arrowEdge: .leading) { HistoryPanelView(model: model) } }
  else { content }
 }
}

@MainActor struct HistoryPanelView: View {
 @Bindable var model: BrowserModel
 @State private var query = ""
 @State private var period = 0
 @State private var section = 0
 @State private var entries: [BrowserHistoryEntry] = []
 @State private var loading = false
 @State private var deleting: Set<String> = []
 @State private var error = ""
 @State private var request = UUID()
 @FocusState private var focused: Bool
 private var taskKey: String { [model.profile, String(model.extensionsReady), String(section), String(period), query].joined(separator: "\0") }
 private var closedTabs: [SavedTab] {
  model.recentlyClosed.reversed().filter { query.isEmpty || ($0.title + " " + $0.url).localizedCaseInsensitiveContains(query) }
 }
 private var groups: [String] { var seen: Set<String> = []; return entries.map(\.displayDay).filter { seen.insert($0).inserted } }
 private func load() async {
  let job = UUID(), owner = model.profile, needle = query
  request = job; loading = true; error = ""
  defer { if request == job { loading = false } }
  guard section == 0 else { return }
  do {
   if !needle.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
   let today = Calendar.current.startOfDay(for: .now)
   let since = period == 1 ? today : period == 2 ? Calendar.current.date(byAdding: .day, value: -6, to: today) : nil
   let result = try await model.historySearch.search(needle, limit: 200, since: since)
   try Task.checkCancellation()
   guard request == job, model.profile == owner else { return }
   entries = result
  } catch is CancellationError { }
  catch { if request == job { self.error = error.localizedDescription } }
 }
 private func open(_ entry: BrowserHistoryEntry, newTab: Bool) {
  model.historyPopoverOpen = false
  if newTab { model.newTab(entry.url) } else { model.navigate(entry.url); model.select(model.selected) }
 }
 private func remove(_ entry: BrowserHistoryEntry) {
  guard deleting.insert(entry.id).inserted else { return }
  let owner = model.profile
  Task {
   defer { deleting.remove(entry.id) }
   do {
    try await model.historySearch.remove(entry.removalID)
    guard model.profile == owner else { return }
    entries.removeAll { $0.id == entry.id }; error = ""
   } catch { if model.profile == owner { self.error = error.localizedDescription } }
  }
 }
 private func allHistory() {
  var url = URLComponents(string: "taiga://history/")!
  if !query.isEmpty { url.queryItems = [.init(name: "q", value: query)] }
  model.historyPopoverOpen = false; model.newTab(url.url!.absoluteString)
 }
 var body: some View {
  VStack(spacing: 0) {
   HStack {
    Text("История").font(.title3.weight(.semibold)); Spacer()
    if loading { ProgressView().controlSize(.small) }
    Button { model.historyPopoverOpen = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Закрыть историю").accessibilityLabel("Закрыть историю")
   }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
   Picker("Раздел истории", selection: $section) { Text("Посещения").tag(0); Text("Закрытые вкладки").tag(1) }
    .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.bottom, 10)
   TextField("Найти сайт или страницу", text: $query).textFieldStyle(.roundedBorder).focused($focused).padding(.horizontal, 16)
   if section == 0 {
   Picker("Период", selection: $period) { Text("Все").tag(0); Text("Сегодня").tag(1); Text("7 дней").tag(2) }
    .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.vertical, 10)
   Divider()
   List {
    ForEach(groups, id: \.self) { group in
     Section(group) {
      ForEach(entries.filter { $0.displayDay == group }) { entry in
       HStack(spacing: 8) {
        Button { open(entry, newTab: false) } label: {
         HStack(spacing: 10) {
          Image(systemName: "globe").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 22)
          VStack(alignment: .leading, spacing: 3) {
           Text(entry.title.isEmpty ? entry.url : entry.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
           Text(URL(string: entry.url)?.host ?? entry.url).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 4)
          if let date = entry.date { Text(date, format: .dateTime.hour().minute()).font(.caption2).monospacedDigit().foregroundStyle(.secondary) }
         }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }.buttonStyle(.plain)
        Menu {
         Button("Открыть в новой вкладке") { open(entry, newTab: true) }
         Button("Скопировать адрес") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.url, forType: .string) }
         Divider()
         Button(role: .destructive) { remove(entry) } label: { Label("Удалить из истории", systemImage: "trash") }.disabled(deleting.contains(entry.id) || entry.removals.isEmpty)
        } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Действия с записью истории")
       }.padding(.vertical, 4).disabled(loading || deleting.contains(entry.id))
      }
     }
    }
   }.listStyle(.inset).scrollContentBackground(.hidden)
    .overlay {
     if entries.isEmpty && !loading {
      ContentUnavailableView(AppConfiguration.isPrivate ? "Режим инкогнито" : "Нет посещений", systemImage: "clock", description: Text(AppConfiguration.isPrivate ? "Посещения в этом окне не сохраняются." : query.isEmpty ? "Открытые страницы появятся здесь." : "Попробуй другое название или адрес."))
     }
    }
   } else {
    List(closedTabs, id: \.id) { tab in
     let owner = model.profile
     HStack(spacing: 8) {
      Button {
       if model.reopenClosedTab(id: tab.id, profile: owner) != nil { model.historyPopoverOpen = false }
      } label: {
       HStack(spacing: 10) {
        Image(systemName: tab.pinned ? "pin.fill" : "arrow.uturn.backward").foregroundStyle(.secondary).frame(width: 22)
        VStack(alignment: .leading, spacing: 3) {
         Text(tab.title.isEmpty ? tab.url : tab.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
         Text(URL(string: tab.url)?.host ?? tab.url).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 4)
       }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).padding(.vertical, 6)
      }.buttonStyle(.plain).help("Восстановить вкладку")
      Menu {
       Button(role: .destructive) {
        do { try model.removeClosedTab(id: tab.id, profile: owner); error = "" }
        catch { self.error = error.localizedDescription }
       } label: { Label("Убрать из списка", systemImage: "trash") }
      } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }
       .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Действия с закрытой вкладкой")
     }
    }.listStyle(.inset).scrollContentBackground(.hidden)
     .overlay { if closedTabs.isEmpty { ContentUnavailableView("Нет закрытых вкладок", systemImage: "arrow.uturn.backward", description: Text(query.isEmpty ? "Здесь появятся закрытые вкладки этого профиля." : "Попробуй другое название или адрес.")) } }
   }
   if !error.isEmpty { HStack { Text(error).font(.caption).foregroundStyle(.secondary); Spacer(); Button("Повторить") { Task { await load() } } }.padding(.horizontal, 16).padding(.bottom, 8) }
   Divider()
   VStack(spacing: 8) {
    if section == 0 && entries.count == 200 { Text("Показаны последние 200 совпадений").font(.caption2).foregroundStyle(.secondary) }
    HStack {
     Button("Полная история…") { allHistory() }
     Spacer()
     Button("Очистить…") { model.historyPopoverOpen = false; model.newTab("taiga://settings/clearBrowserData") }.disabled(AppConfiguration.isPrivate)
    }
   }.padding(12)
  }.frame(width: 420, height: 550).background(.regularMaterial)
   .task(id: taskKey) { await load() }
   .onAppear { focused = true }
   .onChange(of: model.profile) { query = ""; section = 0; entries = []; error = "" }
   .onExitCommand { model.historyPopoverOpen = false }
 }
}
