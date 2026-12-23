import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension MiniAppRailSheet {
 var target: MotionTarget {
  switch self {
  case .manager: .manager
  case .add: .addSite
  case .colors: .theme
  }
 }
}

struct MiniAppIcon: View {
 let app: MiniApp
 @Bindable var model: BrowserModel
 private var image: NSImage? {
  model.miniAppIcons[app.id] ?? model.miniAppPages[app.id]?.favicon ?? model.tabs.first(where: { URL(string: $0.url)?.host == URL(string: app.url)?.host && $0.favicon != nil })?.favicon
 }
 var body: some View {
  if let image { Image(nsImage: image).resizable().renderingMode(.original).interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 23, height: 23) }
  else { Image(systemName: app.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).frame(width: 29, height: 29).background(app.id == "yandex-mail" ? Color.orange.gradient : app.id == "max" ? Color.indigo.gradient : Color.cyan.gradient, in: .rect(cornerRadius: 8)) }
 }
}
struct AssistantIcon: View {
 let app: MiniApp
 let model: BrowserModel
 let size: CGFloat
 private static let logos: [String: NSImage] = {
  guard let directory = Bundle.main.resourceURL?.appendingPathComponent("MiniApps") else { return [:] }
  return Dictionary(uniqueKeysWithValues: AssistantPreset.allCases.compactMap { preset in
   NSImage(contentsOf: directory.appendingPathComponent(preset.iconName + ".png")).map { (preset.id, $0) }
  })
 }()
 var body: some View {
  Group {
   if let logo = Self.logos[app.id] {
    Image(nsImage: logo).resizable().renderingMode(.original).interpolation(.high).aspectRatio(contentMode: .fit)
   } else { MiniAppIcon(app: app, model: model) }
  }.frame(width: size, height: size).accessibilityHidden(true)
 }
}
struct AssistantPanelButton: View {
 let model: BrowserModel
 var body: some View {
  let app = model.miniApps.assistant
  let open = model.rightMiniAppID == app.id
  let label = "Панель \(app.title)"
  Button { model.toggleAssistant() } label: {
   AssistantIcon(app: app, model: model, size: 23)
    .frame(width: 30, height: 30)
    .background(open ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 9))
  }.buttonStyle(.plain).help(label).accessibilityLabel(label)
   .motionTarget(.assistant).accessibilityIdentifier("miniapps.assistant")
   .contextMenu { Button("Выбрать нейросеть…") { model.showAssistantSettings() } }
 }
}
struct AssistantPicker: View {
 let model: BrowserModel
 @State private var error: String?
 var body: some View {
  LabeledContent("Нейросеть") {
   HStack(spacing: 8) {
    AssistantIcon(app: model.miniApps.assistant, model: model, size: 20)
    Picker("Нейросеть", selection: Binding(get: { model.miniApps.assistantID }, set: select)) {
     ForEach(model.miniApps.assistantOptions) { app in Text(app.title).tag(app.id) }
    }.labelsHidden().fixedSize()
   }
  }
  if let error { Text(error).font(.caption).foregroundStyle(.red) }
 }
 private func select(_ id: String) {
  guard id != model.miniApps.assistantID else { return }
  do { try model.saveMiniApps(model.miniApps.selectingAssistant(id)); error = nil }
  catch { self.error = error.localizedDescription }
 }
}
struct AssistantSiteForm: View {
 let model: BrowserModel
 @State private var title = ""
 @State private var address = ""
 @State private var error: String?
 var body: some View {
  LabeledContent("Название") {
   TextField("Название", text: $title, prompt: Text("Мой чат")).labelsHidden().frame(maxWidth: 350)
  }
  LabeledContent("Адрес чата") {
   TextField("Адрес чата", text: $address, prompt: Text("https://")).labelsHidden().frame(maxWidth: 350)
  }
  Button("Добавить и выбрать") {
   do {
    try model.saveMiniApps(model.miniApps.addingAssistant(title: title, url: address))
    title = ""; address = ""; error = nil
   } catch { self.error = error.localizedDescription }
  }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  if let error { Text(error).font(.caption).foregroundStyle(.red) }
 }
}
struct MiniAppRail: View {
 @Bindable var model: BrowserModel
 @Environment(\.colorScheme) private var scheme
 @Environment(\.colorSchemeContrast) private var contrast
 private var websites: some View {
  VStack(spacing: 6) {
     ForEach(model.miniApps.apps) { app in
      Button { model.toggleMiniApp(app.id) } label: {
       MiniAppIcon(app: app, model: model).frame(width: 38, height: 38)
        .contentShape(.rect)
        .overlay(alignment: .topTrailing) {
         if model.railNoticeID == app.id {
          Circle().fill(.red).stroke(.white, lineWidth: 1.5).frame(width: 8, height: 8).padding(3)
         }
        }
        .background(model.visibleMiniAppID == app.id ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 10))
        .overlay(alignment: .bottomTrailing) { if model.miniAppPages[app.id]?.capturing == true { Circle().fill(.orange).frame(width: 6, height: 6).padding(4) } }
      }.buttonStyle(.plain).help(app.title).accessibilityLabel("Мини-приложение: \(app.title)")
       .motionTarget(.site(app.id)).id(app.id)
       .accessibilityIdentifier("miniapps.app." + app.id)
       .contextMenu {
        Button("Открыть в панели") { do { try model.openMiniApp(app.id) } catch { model.status = error.localizedDescription } }
        Button("Открыть во вкладке") { model.newTab(model.miniAppPages[app.id]?.url ?? app.url) }
        if let page = model.miniAppPages[app.id], page.live {
         Button("Назад") { TAEngineAction(page.id, 0) }.disabled(!page.back)
         Button("Обновить") { TAEngineAction(page.id, 2) }
         Button("Выгрузить") { model.closeMiniApp(app.id) }
        }
        Button("Удалить из панели", role: .destructive) { do { try model.removeMiniApp(app.id) } catch { model.status = error.localizedDescription } }
       }
     }

   IconButton(symbol: "plus", label: "Добавить мини-приложение") { model.miniAppRailSheet = .add }.motionTarget(.addSite)
  }
 }
 private var tools: some View {
  VStack(spacing: 6) {
   LibraryButton(model: model, section: .history, anchor: .rail)
   LibraryButton(model: model, section: .bookmarks, anchor: .rail)
   LibraryButton(model: model, section: .downloads, anchor: .rail)
   IconButton(symbol: "play.rectangle", label: "Перевод видео", enabled: model.current?.isNewTab == false) { model.showVideoTranslation() }
   IconButton(symbol: "camera", label: "Снимок страницы", enabled: model.current?.live == true && model.current?.isNewTab == false) { model.coordinator?.savePageScreenshot() }
   SpringMenu { closeMenu in
    ForEach([BrowserTheme.system, .light, .dark], id: \.self) { theme in
     Button { closeMenu(); model.preferences.theme = theme; model.preferencesChanged() } label: {
      if model.preferences.theme == theme { Label(theme.title, systemImage: "checkmark") }
      else { Text(theme.title) }
     }
    }
    Divider()
    Button("Цветовая схема…", systemImage: "paintpalette") { closeMenu(); model.miniAppRailSheet = .colors }
   } label: { Image(systemName: "moon").foregroundStyle(model.palette(for: scheme).symbols(contrast)).font(.system(size: 17)).frame(width: 30, height: 30) }.fixedSize().accessibilityIdentifier("miniapps.theme").motionTarget(.theme).help("Тема TAIGA").accessibilityLabel("Тема TAIGA")
  }.padding(.top, 8)
 }
 var body: some View {
  GeometryReader { geometry in
   VStack(spacing: 3) {
    ScrollView(.vertical) { tools }.scrollIndicators(.hidden).frame(maxHeight: .infinity, alignment: .top)
    Divider().padding(.horizontal, 10)
    ScrollViewReader { proxy in
     ScrollView(.vertical) { websites }
      .scrollIndicators(.hidden)
      .onChange(of: model.railNoticeID, initial: true) { _, id in
       if let id { proxy.scrollTo(id) }
      }
    }.frame(height: min(CGFloat(model.miniApps.apps.count) * 44 + 36, max(80, geometry.size.height * 0.45)))
    IconButton(symbol: "square.grid.2x2", label: "Настроить мини-приложения") { model.miniAppRailSheet = .manager }
     .motionTarget(.manager).accessibilityIdentifier("miniapps.manage")
     .padding(.bottom, 8)
   }.frame(width: geometry.size.width, height: geometry.size.height)
  }
   .background { if !model.miniApps.showRail { model.palette(for: scheme).bar.color } }
   .overlay(alignment: .trailing) { Rectangle().fill(.primary.opacity(0.08)).frame(width: 0.5) }
   .environment(\.browserSymbolColor, model.palette(for: scheme).symbols(contrast))
   .task(id: model.miniAppIconTaskKey) { await model.loadMiniAppIcons() }
 }
}
struct MiniAppManagerView: View {
 @Bindable var model: BrowserModel
 @Environment(\.dismiss) private var dismiss
 @State private var title = ""
 @State private var address = ""
 @State private var error = ""
 @State private var dialogID = UUID()
 private func save(_ change: (inout MiniAppLibrary) -> Void) {
  var next = model.miniApps; change(&next)
  do { try model.saveMiniApps(next); error = "" } catch { self.error = error.localizedDescription }
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 14) {
   HStack { PanelHeading(title: "Мини-приложения", symbol: "square.grid.2x2.fill", color: .teal, compact: true); Spacer(); Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("miniapps.done") }
   Toggle("Показывать панель слева", isOn: Binding(get: { model.miniApps.showRail }, set: { value in save { $0.showRail = value } }))
   AssistantPicker(model: model)
   ScrollView {
    VStack(spacing: 8) { ForEach(model.miniApps.apps) { app in
     HStack(spacing: 10) {
      MiniAppIcon(app: app, model: model)
      VStack(alignment: .leading, spacing: 2) { Text(app.title); Text(URL(string: app.url)?.host ?? app.url).font(.caption).foregroundStyle(.secondary) }
      Spacer()
      Button { do { try model.saveMiniApps(model.miniApps.moving(app.id, by: -1)) } catch { self.error = error.localizedDescription } } label: { Image(systemName: "chevron.up") }.help("Выше")
      Button { do { try model.saveMiniApps(model.miniApps.moving(app.id, by: 1)) } catch { self.error = error.localizedDescription } } label: { Image(systemName: "chevron.down") }.help("Ниже")
      Button(role: .destructive) {
       if model.miniAppPages[app.id]?.live == true {
        let owner = model.profile; dismiss()
        Task { @MainActor in
         for _ in 0..<100 {
          if model.nativeSheet == nil && model.coordinator?.hasAttachedSheet != true { break }
          try? await Task.sleep(for: .milliseconds(30))
         }
         guard model.profile == owner else { return }
         do { try model.removeMiniApp(app.id) } catch { model.status = error.localizedDescription }
        }
       } else { do { try model.removeMiniApp(app.id) } catch { self.error = error.localizedDescription } }
      } label: { Image(systemName: "trash") }.help("Удалить из панели")
     }.padding(8).background(.primary.opacity(0.04), in: .rect(cornerRadius: 9))
    } }
   }.frame(minHeight: 120, maxHeight: 260).padding(8).panelSurface(radius: 16)
   Divider()
   TextField("Название", text: $title)
   TextField("Адрес сайта", text: $address)
   Button("Добавить сайт") { do { try model.saveMiniApps(model.miniApps.adding(title: title, url: address)); title = ""; address = ""; error = "" } catch { self.error = error.localizedDescription } }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || address.trimmingCharacters(in: .whitespaces).isEmpty)
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   Text("Сайты используют вход выбранного профиля. Загружаются только после открытия.").font(.caption).foregroundStyle(.secondary)
  }.padding(22).frame(width: 450).textFieldStyle(.roundedBorder).toggleStyle(.switch).panelBackground()
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
extension WindowCoordinator {
 func savePageScreenshot() {
  guard canRunBrowserCommands, let tab = model.current, tab.live, !tab.isNewTab else { return }
  let owner = model.profile, instance = tab.instance
  Task { [weak self] in
   guard let self else { return }
   do {
    let shot = try await model.devtools(instance.id, "Page.captureScreenshot", ["format": "png", "fromSurface": true, "captureBeyondViewport": false])
    guard model.profile == owner, model.current?.instance == instance, canRunBrowserCommands,
          let encoded = shot["data"] as? String, encoded.utf8.count <= 45_000_000, let bytes = Data(base64Encoded: encoded) else { return }
    let panel = NSSavePanel(); panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = "Снимок страницы.png"
    panel.beginSheetModal(for: window) { [weak self] response in
     guard response == .OK, let url = panel.url else { return }
     do { try bytes.write(to: url, options: .atomic) } catch { self?.model.status = error.localizedDescription }
    }
   } catch { model.status = error.localizedDescription }
  }
 }
}
