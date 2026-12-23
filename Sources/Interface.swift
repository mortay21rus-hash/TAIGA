import SwiftUI
import AppKit
import UniformTypeIdentifiers

private let pageTranslationLanguageSettings = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension?translation")!

struct IconButton: View {
 @Environment(\.browserSymbolColor) private var symbolColor
 let symbol: String; let label: String; var enabled = true; let action: () -> Void
 var body: some View { Button(action: action) { Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(symbolColor).frame(width: 30, height: 30) }.buttonStyle(.plain).disabled(!enabled).help(BrowserUI.string(label)).accessibilityLabel(BrowserUI.string(label)) }
}
struct ToolbarView: View {
 @Bindable var model: BrowserModel
 let addressSuggestions: AddressSuggestionsController
 @FocusState private var addressFocused: Bool
 @Environment(\.colorScheme) private var scheme
 @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
 @Environment(\.colorSchemeContrast) private var contrast
 @State private var addressInput = ""
 @State private var siteSearchMode: NativeSearchEngine?
 @State private var translatePopover = false
 @State private var extensionsPopover = false
 @State private var pageInformation = false
 init(model: BrowserModel, addressSuggestions: AddressSuggestionsController) {
  self.model = model
  self.addressSuggestions = addressSuggestions
 }
 private var toolbarContent: some View {
  let palette = model.palette(for: scheme)
  let blur = model.usesPanelBlur(reduceTransparency: reduceTransparency)
  return VStack(spacing: 0) {
   if model.preferences.sidebar {
    HStack { Text("TAIGA").font(.system(size: 12, weight: .semibold)).tracking(2); Spacer() }.foregroundStyle(palette.strip.ink).padding(.leading, 100).frame(height: 36).contentShape(.rect).gesture(WindowDragGesture())
   } else {
    TabsView(model: model, sidebar: false, palette: palette)
     .background { Color.clear.contentShape(.rect).gesture(WindowDragGesture()) }
   }
   HStack(spacing: 5) {
    IconButton(symbol: "sidebar.left", label: model.miniAppRailVisible ? "Скрыть панель мини-приложений" : "Показать панель мини-приложений") { model.toggleMiniAppRail() }
     .motionTarget(.rail).accessibilityIdentifier("miniapps.toggleRail")
    IconButton(symbol: "chevron.left", label: "Назад", enabled: model.current?.back == true || model.current?.blockedHost != nil) { model.action(0) }
     .contextMenu { Button("История этой вкладки…") { model.showTabHistory() } }
     .springPopover(isPresented: $model.tabHistoryPopoverOpen, arrowEdge: .top) { TabNavigationView(model: model) }
    IconButton(symbol: "chevron.right", label: "Вперёд", enabled: model.current?.forward == true) { model.action(1) }
     .contextMenu { Button("История этой вкладки…") { model.showTabHistory() } }
    IconButton(symbol: model.current?.loading == true ? "xmark" : "arrow.clockwise", label: "Обновить") { model.action(model.current?.loading == true ? 3 : 2) }
    if model.preferences.showHomeButton { IconButton(symbol: "house", label: "Домашняя страница") { model.openHomePage() } }
    HStack(spacing: 9) {
     if model.current?.isExtensionApproval == true {
      Label(ExtensionPackageApproval.title, systemImage: "puzzlepiece.extension")
       .font(.system(size: 13)).foregroundStyle(palette.field.ink).frame(maxWidth: .infinity, alignment: .leading)
     } else {
      if AppConfiguration.isPrivate { Image(systemName: "eye.slash.fill").foregroundStyle(palette.field.ink).help("Инкогнито") }
      Button { pageInformation.toggle() } label: { Image(systemName: model.current?.isNewTab == true ? "magnifyingglass" : "slider.horizontal.3").foregroundStyle(palette.field.ink.opacity(0.75)).font(.system(size: 12)).frame(width: 20, height: 28) }
       .buttonStyle(.plain).disabled(model.current?.live != true || model.current?.blockedHost != nil).help("Информация о странице").accessibilityLabel("Информация о странице")
       .springPopover(isPresented: $pageInformation) { PageInformationView(model: model) { pageInformation = false } }
      if let engine = siteSearchMode {
       Button(action: exitSiteSearch) {
        HStack(spacing: 4) {
         Text(engine.displayName).lineLimit(1)
         Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
        }.font(.caption).padding(.horizontal, 7).padding(.vertical, 3)
         .background(.quaternary, in: .capsule)
       }.buttonStyle(.plain).foregroundStyle(palette.field.ink).frame(maxWidth: 125)
        .accessibilityLabel("Выйти из поиска на \(engine.displayName)")
      }
      TextField(siteSearchMode == nil ? "Поиск или адрес сайта" : "Запрос для сайта", text: addressBinding)
       .textFieldStyle(.plain).font(.system(size: 13)).focused($addressFocused)
       .foregroundStyle(palette.field.ink)
       .tint(palette.fieldIsColored ? palette.field.ink : Color.accentColor)
       .environment(\.colorScheme, palette.field.dark ? .dark : .light)
       .onSubmit(submitAddress)
       .onKeyPress(.tab, phases: .down) { key in
        guard key.modifiers.isEmpty, let engine = siteSearchCandidate,
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .ignored }
        enterSiteSearch(engine)
        return .handled
       }
       .onKeyPress(.downArrow) { moveAddressSuggestion(1) }
       .onKeyPress(.upArrow) { moveAddressSuggestion(-1) }
       .onExitCommand {
        if siteSearchMode != nil { exitSiteSearch() }
        else { endAddressEditing(restorePageFocus: true) }
       }
      if let engine = siteSearchCandidate {
       Button { enterSiteSearch(engine) } label: {
        Text("Tab").foregroundStyle(palette.field.ink).font(.caption.monospaced()).padding(.horizontal, 6).padding(.vertical, 2)
         .background(.quaternary, in: .rect(cornerRadius: 4))
       }.buttonStyle(.plain).accessibilityLabel("Поиск на \(engine.displayName)")
        .help("Поиск на \(engine.displayName) по Tab")
      }
      IconButton(symbol: model.bookmarks.contains(where: { $0.url == model.current?.url }) ? "star.fill" : "star", label: "Добавить в закладки") { model.bookmark() }
     }
    }.padding(.horizontal, 12).frame(height: 32)
    .environment(\.browserSymbolColor, palette.field.ink)
    .background(palette.field.color, in: .capsule)
    .overlay {
     if addressFocused { Capsule().strokeBorder(palette.field.ink.opacity(contrast == .increased ? 0.8 : 0.23), lineWidth: 1).allowsHitTesting(false) }
    }
    .background {
     AddressSuggestionsAnchor(controller: addressSuggestions, endEditing: endAddressEditing)
    }
    IconButton(symbol: "character.bubble", label: "Перевод на русский") { translatePopover.toggle() }.springPopover(isPresented: $translatePopover) {
     VStack(alignment: .leading, spacing: 14) {
      PanelHeading(title: "Перевод на русский", symbol: "character.bubble.fill", color: .indigo, compact: true)
      Toggle("Переводить иностранные страницы", isOn: $model.preferences.autoTranslate).onChange(of: model.preferences.autoTranslate) { model.preferencesChanged() }
      Button(model.translating ? "Отменить перевод" : model.current?.translated == true ? "Показать оригинал" : "Перевести страницу") {
       Task { await model.toggleTranslation() }
      }.disabled(model.current?.isNewTab != false)
      if let tab = model.current, tab.translated, tab.translationSystemState == .waitingForRetry {
       Button("Повторить недостающий перевод") { Task { await model.prepareTranslation(tab: tab) } }
        .disabled(tab.loading || model.translating)
      }
      if let tab = model.current, tab.live, tab.blockedHost == nil,
         let site = tab.pageTranslationHost {
       Toggle("Автоперевод на этом сайте", isOn: Binding(
        get: { !model.pageTranslationExcludedSites.contains(site) },
        set: { allowed in Task { await model.setPageTranslationExcluded(!allowed, for: site) } }
       )).disabled(!model.preferences.autoTranslate).help(site)
       PageTranslationSourcePicker(model: model, tab: tab).disabled(tab.loading || model.translating)
      }
      if let progress = model.current?.translationPackProgress {
       ProgressView(value: progress.fraction) {
        Text(progress.retrying ? "Повторная загрузка языкового пакета…" : "Загрузка языкового пакета…")
       } currentValueLabel: {
        Text("\(progress.percent)%").monospacedDigit()
       }.font(.caption).foregroundStyle(.secondary)
      } else if let message = model.current?.translationMessage, !message.isEmpty {
       Text(message).font(.caption).foregroundStyle(.secondary)
      }
      if let languages = model.current?.translationMissingLanguages, !languages.isEmpty {
       let locale = BrowserUI.locale
       let names = languages.map { "«\((locale.localizedString(forIdentifier: $0) ?? $0).capitalized)»" }.sorted()
       let packs = (names + [BrowserUI.string("«Русский»")]).formatted(.list(type: .and).locale(locale))
       Text("В разделе «Языки перевода» загрузите \(packs), если они ещё не установлены. После загрузки вернитесь в TAIGA.").font(.caption).foregroundStyle(.secondary)
       Link("Открыть настройки macOS…", destination: pageTranslationLanguageSettings)
      }
      Divider()
      Button("Перевод видео…", systemImage: "play.rectangle") { model.showVideoTranslation(); translatePopover = false }.buttonStyle(.glass)
      Text("Страницы переводятся на Mac. Для живой озвучки видео требуется вход в аккаунт Яндекса.").font(.caption).foregroundStyle(.secondary)
     }.toggleStyle(.switch).padding(18).frame(width: 350).panelBackground()
    }
    IconButton(symbol: "puzzlepiece.extension", label: "Расширения") { extensionsPopover.toggle() }.springPopover(isPresented: $extensionsPopover) {
     ExtensionsView(model: model) { id in extensionsPopover = false; Task { do { try await model.invokeExtension(id) } catch { model.status = error.localizedDescription } } }
    }
    if !model.miniApps.showRail { LibraryButton(model: model, section: .bookmarks, anchor: .toolbar) }
    LibraryButton(model: model, section: .history, anchor: .toolbar)
    LibraryButton(model: model, section: .downloads, anchor: .toolbar)
    IconButton(symbol: "play.rectangle", label: "Аудио и видео") { model.mediaPopoverOpen.toggle() }.springPopover(isPresented: $model.mediaPopoverOpen) { MediaControlsView(model: model) }
    PageActionsMenu(model: model)
    AssistantPanelButton(model: model)
    SpringMenu { closeMenu in
     Button("Новое окно инкогнито", systemImage: "eye.slash") { closeMenu(); model.coordinator?.privateWindowAction() }
     Divider()
     ForEach(BrowserModel.profiles, id: \.0) { item in Button { closeMenu(); model.switchProfile(item.0) } label: { if model.profile == item.0 { Label(BrowserUI.string(item.1), systemImage: "checkmark") } else { Text(BrowserUI.string(item.1)) } } }
    } label: { Image(systemName: "person.crop.circle.fill").font(.system(size: 22)).foregroundStyle(palette.symbols(contrast)) }.fixedSize().accessibilityIdentifier("toolbar.profile").help("Профиль: \(model.profileTitle)")
    IconButton(symbol: "gearshape", label: "Настройки TAIGA") { model.showSettings() }.motionTarget(.settings)
   }.frame(height: 44).padding(.horizontal, 10)
    .environment(\.browserSymbolColor, palette.symbols(contrast))
   if model.preferences.showBookmarks { HStack(spacing: 18) {
    ForEach(model.bookmarks.prefix(8)) { b in
     Button { model.navigate(b.url) } label: {
      HStack(spacing: 5) {
       if let image = model.bookmarkFavicon(b.url) {
        Image(nsImage: image).resizable().scaledToFit().frame(width: 13, height: 13).accessibilityHidden(true)
       } else { Image(systemName: "globe").font(.system(size: 10)).frame(width: 13).accessibilityHidden(true) }
       Text(b.title).font(.system(size: 11)).lineLimit(1)
      }
     }.buttonStyle(.plain).contextMenu { Button("Удалить закладку") { model.bookmarks.removeAll { $0.id == b.id }; model.scheduleSave() } }
    }
    Spacer(minLength: 0)
   }.padding(.horizontal, 16).frame(height: 24).foregroundStyle(palette.bar.ink) }
  }
  .background {
   TabShelf(navigationHeight: model.preferences.showBookmarks ? 68 : 44)
    .fill(palette.stripFill, style: FillStyle(eoFill: true))
    .opacity(palette.stripOpacity(blur: blur))
  }
 }
 var body: some View {
  toolbarWithAddressEditing
   // Sheets must outlive a temporary rail and stay attached to the main window.
   .springSheet(item: $model.miniAppRailSheet, from: model.miniAppRailSheet?.target) { sheet in
    switch sheet {
    case .manager, .add: MiniAppManagerView(model: model)
    case .colors: BrowserThemePicker(model: model) { model.preferences.theme = $0; model.preferencesChanged() }
    }
   }
   .onChange(of: model.profile) {
    resetAddressEditing()
    model.mediaPopoverOpen = false
    model.mediaReferences.removeAll()
   }
   .onChange(of: model.selected) {
    resetAddressEditing()
   }
   .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
    Task { await model.retryPageTranslationIfLanguageInstalled() }
   }
 }
 private var toolbarWithAddressEditing: some View {
  toolbarContent
   .onAppear { addressInput = model.address }
   .onDisappear { addressSuggestions.dismiss() }
   .onChange(of: model.address) { _, address in if !addressFocused { addressInput = address } }
   .onChange(of: addressFocused) { _, focused in
    if focused { refreshAddressSearchCatalog() }
    else { resetAddressEditing() }
   }
   .onChange(of: model.preferences.localSuggestions) { _, enabled in if !enabled { addressSuggestions.dismiss() } }
   .onChange(of: model.extensionsReady) { _, ready in if addressFocused && ready { refreshAddressSearchCatalog() } }
   .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in addressSuggestions.dismiss() }
   .onReceive(NotificationCenter.default.publisher(for: .taigaFocusAddress)) { _ in
    siteSearchMode = nil
    addressSuggestions.dismiss()
    addressInput = model.address
    if addressFocused { refreshAddressSearchCatalog() }
    else { addressFocused = true }
   }
 }
 private var siteSearchCandidate: NativeSearchEngine? {
  guard addressFocused, siteSearchMode == nil, !model.isTransitioning else { return nil }
  return model.siteSearchCatalog?.match(addressInput)
 }
 private var addressBinding: Binding<String> { Binding(get: { addressInput }, set: editAddress) }
 private func refreshAddressSearchCatalog() {
  guard siteSearchMode == nil else { return }
  Task { await model.refreshSiteSearchCatalog() }
 }
 private func editAddress(_ text: String) {
  guard text != addressInput else { return }
  addressInput = text
  if addressFocused && siteSearchMode == nil { addressSuggestions.update(text) }
 }
 private func endAddressEditing(restorePageFocus: Bool) {
  addressFocused = false
  if restorePageFocus { addressSuggestions.cancel() }
  else { addressSuggestions.dismiss() }
 }
 private func resetAddressEditing() {
  siteSearchMode = nil
  addressFocused = false
  addressSuggestions.dismiss()
  addressInput = model.address
 }
 private func enterSiteSearch(_ engine: NativeSearchEngine) {
  addressSuggestions.dismiss()
  siteSearchMode = engine
  addressInput = ""
  addressFocused = true
 }
 private func exitSiteSearch() {
  guard let engine = siteSearchMode else { return }
  siteSearchMode = nil
  addressInput = engine.keyword
  addressFocused = true
 }
 private func submitAddress() {
  if let engine = siteSearchMode {
   let query = addressInput.trimmingCharacters(in: .whitespacesAndNewlines)
   guard !query.isEmpty else { return }
   if model.searchSite(engine, query: query) { addressFocused = false }
   else { model.status = "Поиск по сайту изменился. Выбери его снова." }
   return
  }
  let item = addressSuggestions.selected, text = addressInput
  addressFocused = false
  addressSuggestions.accept(text, item: item)
 }
 private func moveAddressSuggestion(_ direction: Int) -> KeyPress.Result {
  guard addressFocused, !addressSuggestions.rows.isEmpty,
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .ignored }
  addressSuggestions.move(direction); return .handled
 }
}
private struct PageTranslationSourcePicker: View {
 let model: BrowserModel
 let tab: BrowserTab
 private static let locale = Locale(identifier: "ru")
 private static let sources = OfflineTranslationCatalog.sourceLanguageCodes.sorted {
  name($0).compare(name($1), locale: locale) == .orderedAscending
 }

 var body: some View {
  Picker("Язык страницы", selection: Binding(
   get: { tab.translationSourceOverride ?? "" },
   set: { code in Task { await model.translateWithSource(code.isEmpty ? nil : code, tab: tab) } }
  )) {
   Text("Автоматически").tag("")
   ForEach(Self.sources, id: \.self) { code in Text(Self.name(code)).tag(code) }
  }.pickerStyle(.menu)
 }

 private static func name(_ code: String) -> String {
  (locale.localizedString(forIdentifier: code) ?? code).capitalized(with: locale)
 }
}

private struct ChromeTabLayout: Layout {
 let strip: TabStrip
 let plan: TabStrip.Layout

 func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
  CGSize(width: strip.width, height: plan.height)
 }
 func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
  for (view, frame) in zip(subviews, plan.frames) {
   view.place(at: CGPoint(x: bounds.minX + frame.x, y: bounds.minY + frame.y),
              anchor: .topLeading, proposal: ProposedViewSize(width: frame.width, height: 28))
  }
 }
}
struct TabFavicon: View {
 let tab: BrowserTab; let selected: Bool
 var body: some View {
  if tab.blockedHost == nil, BrowserAddress.internalDisplayURL(tab.url) == nil, let icon = tab.favicon { Image(nsImage: icon).resizable().renderingMode(.original).interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 16, height: 16).accessibilityHidden(true) }
  else { Image(systemName: tab.symbol).font(.system(size: 14)).opacity(selected ? 1 : 0.78).frame(width: 16, height: 16).accessibilityHidden(true) }
 }
}
// Keep the tracking area fixed while the icon moves and the close button appears.
// AppKit clips it to the visible portion of the scrolling strip.
struct TabHoverRegion: NSViewRepresentable {
 @Binding var hovered: Bool

 final class Region: NSView {
  var changed: ((Bool) -> Void)?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func mouseEntered(with event: NSEvent) { changed?(true) }
  override func mouseExited(with event: NSEvent) { changed?(false) }
 }
 func makeNSView(context: Context) -> Region {
  let view = Region()
  // Otherwise visibleRect can span the whole scroll view on modern macOS.
  view.clipsToBounds = true
  view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                      owner: view, userInfo: nil))
  return view
 }
 func updateNSView(_ view: Region, context: Context) {
  view.changed = { hovered = $0 }
 }
}
private struct CompactTabButton: View {
 let model: BrowserModel
 let tab: BrowserTab
 let selected: Bool
 @State private var hovered = false

 var body: some View {
  Button { model.select(tab.id) } label: {
   TabFavicon(tab: tab, selected: selected)
    .offset(x: hovered ? -6 : 0)
    .frame(maxWidth: .infinity, minHeight: 28)
    .contentShape(.rect)
  }
  .buttonStyle(.plain)
  .accessibilityLabel("Вкладка: \(tab.title)")
  .accessibilityAddTraits(selected ? .isSelected : [])
  .accessibilityAction(named: "Закрыть вкладку") { model.close(tab.id) }
  .overlay(alignment: .trailing) {
   if hovered {
    Button { model.close(tab.id) } label: {
     Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
      .frame(width: 14, height: 14).background(.primary.opacity(0.12), in: .circle)
      .frame(width: 16, height: 28).contentShape(.rect)
    }.buttonStyle(.plain).help("Закрыть вкладку").accessibilityLabel("Закрыть \(tab.title)")
   }
  }
  .background { TabHoverRegion(hovered: $hovered) }
 }
}
struct TabsView: View {
 @Bindable var model: BrowserModel; var sidebar: Bool
 let palette: BrowserPalette
 @Environment(\.colorSchemeContrast) private var contrast
 var body: some View {
  if sidebar {
   LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) {
    TabOverviewButton(model: model, palette: palette)
    ForEach(model.ordered) { tab in tabButton(tab, width: TabStrip.preferredWidth) }
    plus
   }
  } else {
   let tabs = model.ordered
   let strip = TabStrip(width: model.windowWidth, count: tabs.count)
   let pinned = tabs.prefix(while: \.pinned).count
   let plan = strip.layout(pinned: pinned, mode: model.preferences.tabWrapMode)
   ScrollViewReader { reader in
    ScrollView(.vertical) {
     ChromeTabLayout(strip: strip, plan: plan) {
      TabOverviewButton(model: model, palette: palette)
      ForEach(tabs) { tab in tabButton(tab, width: plan.tabWidth).id(tab.id) }
      plus
     }
    }
    .scrollIndicators(.hidden)
    .onChange(of: model.selected, initial: true) { reader.scrollTo(model.selected, anchor: .center) }
    .onChange(of: plan.frames) { reader.scrollTo(model.selected, anchor: .center) }
    .onChange(of: tabs.firstIndex { $0.id == model.selected }) { reader.scrollTo(model.selected, anchor: .center) }
   }.frame(height: strip.visibleHeight)
  }
 }
 private var plus: some View {
  Button { model.newTab() } label: {
   Image(systemName: "plus").font(.system(size: 13, weight: .medium))
    .foregroundStyle(palette.symbols(contrast)).frame(width: 23, height: 23)
    .background(palette.bar.color.opacity(palette.colored ? 1 : 0.84), in: .circle)
    .frame(maxWidth: .infinity).frame(height: 28).contentShape(.rect)
  }.buttonStyle(.plain).help("Новая вкладка ⌘T").accessibilityLabel("Новая вкладка")
 }
 private func tabButton(_ tab: BrowserTab, width: Double) -> some View {
  let narrow = width < 96
  let showTitle = !tab.pinned && width >= 68
  let selected = tab.id == model.selected
  return HStack(spacing: 0) {
   if !tab.pinned && width < 54 {
    CompactTabButton(model: model, tab: tab, selected: selected)
   } else {
    Button { model.select(tab.id) } label: {
     HStack(spacing: narrow ? 4 : 7) {
      TabFavicon(tab: tab, selected: selected)
      if showTitle {
       Text(tab.title).font(.system(size: 12)).lineLimit(1)
      }
     }
     .padding(.leading, showTitle ? (narrow ? 5 : 9) : 0)
     .padding(.trailing, showTitle && !narrow ? 9 : 0)
     .frame(maxWidth: .infinity, minHeight: 28, alignment: showTitle ? .leading : .center)
     .contentShape(.rect)
    }.buttonStyle(.plain).accessibilityLabel("Вкладка: \(tab.title)")
     .accessibilityAddTraits(selected ? .isSelected : [])
     .accessibilityAction(named: "Закрыть вкладку") { model.close(tab.id) }
    if !tab.pinned {
     Button { model.close(tab.id) } label: {
      Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).opacity(0.76)
       .frame(width: 24, height: 28).contentShape(.rect)
     }.buttonStyle(.plain).accessibilityLabel("Закрыть \(tab.title)").padding(.trailing, narrow ? 0 : 5)
    }
   }
  }.frame(height: 28)
  .foregroundStyle(selected ? palette.bar.ink : palette.strip.ink)
  .background {
   if selected {
    RoundedRectangle(cornerRadius: 8).fill(palette.selectedFill)
     .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
   }
  }
  .contextMenu {
   Button(tab.pinned ? "Открепить" : "Закрепить") { model.pin(tab.id) }
   Button("Дублировать") { model.newTab(tab.url) }
   Button(tab.muted ? "Включить звук вкладки" : "Выключить звук вкладки") { model.toggleTabSound(tab.id) }
   Menu("Переместить в группу") {
    Button("Вкладки окна") { do { try model.moveTab(tab.id, into: nil) } catch { model.status = error.localizedDescription } }
    ForEach(model.tabGroups) { group in Button(group.title) { do { try model.moveTab(tab.id, into: group.id) } catch { model.status = error.localizedDescription } } }
   }
   Divider()
   Button("Закрыть другие вкладки") { model.closeOtherTabs(keeping: tab.id) }
   Button("Закрыть вкладки справа") { model.closeTabsToRight(of: tab.id) }
   Button("Закрыть") { model.close(tab.id) }
  }.draggable(tab.id) { Label(tab.title, systemImage: "globe").padding(10) }
   .dropDestination(for: String.self, isEnabled: !model.isTransitioning) { values, _ in receiveDrop(values, before: tab.id) }
   .help(tab.title + (tab.displayAddress.isEmpty ? "" : "\n" + tab.displayAddress))
 }
 private func receiveDrop(_ values: [String], before target: String) {
  guard let id = values.first, model.tabs.contains(where: { $0.id == id }), let index = model.ordered.firstIndex(where: { $0.id == target }) else { return }
  do { _ = try model.moveTab(id, to: index) } catch { model.status = error.localizedDescription }
 }
}
private struct ThreatWarningView: View {
 let host: String
 let action: () -> Void
 var body: some View {
  VStack(spacing: 12) {
   Image(systemName: "exclamationmark.shield.fill").font(.largeTitle).foregroundStyle(.orange).accessibilityHidden(true)
   Text("Переход заблокирован").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
   Text(verbatim: host).font(.callout.monospaced()).textSelection(.enabled)
   Text("Этот домен есть в списке угроз HaGeZi.").foregroundStyle(.secondary)
   Button("Вернуться", action: action).buttonStyle(.borderedProminent)
  }
  .multilineTextAlignment(.center)
  .padding(24)
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(Color(nsColor: .windowBackgroundColor))
 }
}
private struct StartSearchField: View {
 let model: BrowserModel
 @State private var query = ""
 @FocusState private var searchFocused: Bool

 var body: some View {
  HStack(spacing: 12) {
   Image(systemName: "magnifyingglass").accessibilityHidden(true)
   TextField("Поиск или адрес сайта", text: $query)
    .textFieldStyle(.plain).focused($searchFocused)
    .accessibilityIdentifier("start.search")
    .onSubmit {
     let input = query
     query = ""
     searchFocused = false
     model.navigate(input)
    }
   Image(systemName: "return").foregroundStyle(.secondary).accessibilityHidden(true)
  }
  .padding(.horizontal, 20).frame(maxWidth: 650).frame(height: 52)
  .startGlass(model, in: .capsule)
  .contentShape(.capsule)
  .simultaneousGesture(TapGesture().onEnded { searchFocused = true })
 }
}
struct NewTabView: View {
 @Bindable var model: BrowserModel
 private static let appIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
 var body: some View {
  if let host = model.current?.blockedHost {
   ThreatWarningView(host: host, action: model.dismissThreatWarning)
  } else {
   startPage
  }
 }
 private var startPage: some View {
  GeometryReader { geometry in
   VStack(spacing: 0) {
    ScrollView {
     VStack(spacing: 26) {
      Spacer(minLength: 24)
      VStack(spacing: 18) {
       if model.startPageVisible && !AppConfiguration.isPrivate {
        StartClockView(model: model, darkInk: model.startPageDarkInk) { model.navigate(StartWeatherSnapshot.sourceURL.absoluteString) }
       }
       VStack(spacing: 6) {
        HStack(spacing: 8) {
         if let icon = Self.appIcon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 30, height: 30).accessibilityHidden(true) }
         Text("TAIGA").font(.system(size: 20, weight: .semibold)).tracking(4)
        }
        Text(AppConfiguration.isPrivate ? "Инкогнито" : "Твоё пространство в интернете").font(.system(size: 12)).opacity(0.8)
       }.foregroundStyle(model.startPageDarkInk ? Color.black.opacity(0.8) : Color.white).shadow(color: .black.opacity(model.startPageDarkInk ? 0.06 : 0.35), radius: 12, y: 3)
      }
      // The window reuses one hosting view for all tabs. Scope editing to this start page.
      if let tab = model.current, tab.isNewTab {
       StartSearchField(model: model).id(tab.instance)
      }
      if AppConfiguration.isPrivate {
       VStack(spacing: 12) {
        Image(systemName: "eye.slash").font(.system(size: 34, weight: .light))
        Text("Приватное окно").font(.title2)
        Text("История, cookies и данные сайтов удалятся при закрытии этого окна. Скачанные файлы останутся на Mac.")
         .font(.system(size: 13)).multilineTextAlignment(.center)
        Text("Сайты и интернет-провайдер по-прежнему видят твою активность.").font(.system(size: 12)).foregroundStyle(.secondary)
       }.padding(24).frame(maxWidth: 480).startGlass(model, in: .rect(cornerRadius: 20))
      } else { StartTileGrid(model: model) }
      Spacer(minLength: 24)
     }.padding(.horizontal, 32).frame(maxWidth: .infinity).frame(minHeight: max(0, geometry.size.height - 56))
    }.scrollIndicators(.hidden)
    HStack {
     Text(model.profileTitle).font(.system(size: 11)).foregroundStyle(model.startPageDarkInk ? Color.black : Color.white).shadow(color: model.startPageDarkInk ? .white : .black, radius: 2)
     Spacer()
     Button { model.showAppearanceSettings() } label: {
      Label("Настроить", systemImage: "slider.horizontal.3").font(.system(size: 12))
       .padding(.horizontal, 12).frame(height: 28).contentShape(.capsule)
     }
     .buttonStyle(.plain)
     .startGlass(model, in: .capsule, interactive: true)
    }.padding(.horizontal, 20).frame(height: 56)
   }
  }
 }
}
struct SidebarView: View {
 @Bindable var model: BrowserModel
 @Environment(\.colorScheme) private var scheme
 @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
 var body: some View {
  let palette = model.palette(for: scheme)
  let blur = model.usesPanelBlur(reduceTransparency: reduceTransparency)
  ScrollView {
   VStack(alignment: .leading, spacing: 15) {
    HStack { Image(systemName: "leaf"); Text("TAIGA").fontWeight(.semibold).tracking(2); Spacer() }
     .foregroundStyle(palette.strip.ink).padding(.top, 12)
    TabsView(model: model, sidebar: true, palette: palette)
   }.padding(12)
  }
  .background(palette.strip.color.opacity(palette.stripOpacity(blur: blur)))
 }
}
extension Notification.Name { static let taigaFocusAddress = Notification.Name("taiga.focusAddress") }
extension BrowserModel {
 func palette(for scheme: ColorScheme) -> BrowserPalette {
  BrowserPalette(previewTheme ?? preferences.theme, systemDark: scheme == .dark)
 }
 func usesPanelBlur(reduceTransparency: Bool) -> Bool {
  preferences.blurPanels && !reduceTransparency && current?.blockedHost == nil
 }

 // TAIGA's own pages and reader UI can no longer infer the Mac theme from Chromium.
 var interfaceTheme: String {
  if let dark = preferences.theme.darkAppearance { return dark ? "dark" : "light" }
  return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
 }
}
private final class MiniAppNoticePanel: NSPanel {
 override var canBecomeKey: Bool { false }
 override var canBecomeMain: Bool { false }

 init(frame: NSRect) {
  super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  isReleasedWhenClosed = false
  isOpaque = false
  backgroundColor = .clear
  hasShadow = false
  hidesOnDeactivate = false
  isExcludedFromWindowsMenu = true
  collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
  contentView?.wantsLayer = true
  contentView?.layer?.masksToBounds = true
 }
}

@MainActor final class WindowCoordinator: NSObject, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
 let window: NSWindow; let model: BrowserModel
 private let addressSuggestions: AddressSuggestionsController
 lazy var privateWindows = PrivateWindows(model: model)
 lazy var textEditor = TextEditingController(model: model)
 lazy var internalPages = InternalPageStyler(model: model)
 lazy var screenshotEditor = ScreenshotEditor()
 let wallpaper = NSView(); let shade = NSView(); let pageBacking = NSView()
 let pageBackdrop: PageBackdrop
 let appRail: NSHostingView<MiniAppRail>
 let leftDivider = MiniPanelDividerView(); let rightDivider = MiniPanelDividerView()
 private let dividerWidth = CGFloat(MiniApp.dividerWidth)
 private let minimumPageWidth: CGFloat = 320
 private let miniAppMotion = MiniAppMotion()
 private var noticePanel: MiniAppNoticePanel?
 private let railWidth: CGFloat = 48
 private var railTarget: (profile: String, visible: Bool)?
 private var railStart: (time: CFTimeInterval, width: CGFloat)?
 private var railDisplayLink: CADisplayLink?
 private var railExtent: CGFloat = 0
 private var railOverlaysPage: Bool { model.railNoticeID != nil || (noticePanel != nil && !model.miniApps.showRail && railExtent > 0) }
 private var appRailWidth: CGFloat { railOverlaysPage ? 0 : railExtent }
 private var tabSidebarWidth: CGFloat { model.preferences.sidebar ? 222 : 0 }
 var visibleLeftPanelWidth: CGFloat = 0; var visibleRightPanelWidth: CGFloat = 0
 let toolbar: NSHostingView<ToolbarView>; let newtab: NSHostingView<NewTabView>; let sidebar: NSHostingView<SidebarView>
 private var auxiliaryThreatWarning: NSHostingView<ThreatWarningView>?
 var findController: FindController?
 private var pageSpeech: PageSpeechController?
 var speechController: PageSpeechController { if let pageSpeech { return pageSpeech }; let value = PageSpeechController(model: model); pageSpeech = value; return value }
 var speechStatus: [String: Any] { pageSpeech?.status ?? ["state": "idle"] }
 func stopSpeech(tab: String? = nil) { if tab == nil || pageSpeech?.sourceID == tab { pageSpeech?.stop() } }
 private enum FullscreenTransition { case entering, exiting }
 private var fullscreenTransition: FullscreenTransition?
 private var pageFullscreen: BrowserInstance?
 private var pageOwnsFullscreenSpace = false
 var isPageFullscreen: Bool { pageFullscreen != nil }
 var observers: [NSObjectProtocol] = []; var eventMonitor: Any?
 private var systemAppearanceObservation: NSKeyValueObservation?
 private var occlusionCheck: Task<Void, Never>?
 private var embeddedOccluded = false
 private var windowHiddenAt: Date?
 private var windowIsShown: Bool { window.isVisible && !window.isMiniaturized && !NSApp.isHidden }
 var hiddenWindowSince: Date? { !windowIsShown && fullscreenTransition == nil ? windowHiddenAt : nil }
 init(window: NSWindow, model: BrowserModel) {
  self.window = window; self.model = model
  addressSuggestions = AddressSuggestionsController(model: model)
  pageBackdrop = PageBackdrop(model: model, window: window)
  appRail = NSHostingView(rootView: MiniAppRail(model: model))
  leftDivider.model = model; leftDivider.left = true; rightDivider.model = model; rightDivider.left = false
  toolbar = NSHostingView(rootView: ToolbarView(model: model, addressSuggestions: addressSuggestions))
  newtab = NSHostingView(rootView: NewTabView(model: model)); sidebar = NSHostingView(rootView: SidebarView(model: model))
  super.init(); toolbar.safeAreaRegions = []; toolbar.sizingOptions = []; newtab.safeAreaRegions = []; sidebar.safeAreaRegions = []; appRail.safeAreaRegions = []; appRail.sizingOptions = []
  window.delegate = self; window.isReleasedWhenClosed = false
  guard let root = window.contentView else { return }
  wallpaper.wantsLayer = true
  wallpaper.layer?.contentsGravity = .resizeAspectFill
  wallpaper.layer?.masksToBounds = true
  root.addSubview(wallpaper); shade.wantsLayer = true; root.addSubview(shade)
  root.addSubview(pageBackdrop.view)
  pageBacking.wantsLayer = true; pageBacking.layer?.backgroundColor = NSColor.white.cgColor; root.addSubview(pageBacking)
  for view in [toolbar, newtab, sidebar, appRail, leftDivider, rightDivider] as [NSView] { root.addSubview(view) }
  refreshWallpaper(); updateAppearance(); layout(); buildMenu()
  for name in [NSNotification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
   observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
    MainActor.assumeIsolated { self?.refreshWallpaper() }
   })
  }
  observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
   MainActor.assumeIsolated { self?.refreshWallpaper() }
  })
  systemAppearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
   MainActor.assumeIsolated {
    guard let self, self.model.preferences.theme == .system else { return }
    self.updateAppearance()
   }
  }
  observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
   MainActor.assumeIsolated { self?.layout() }
  })
  for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification] {
   observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.layout() } })
  }
  observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
   MainActor.assumeIsolated { self?.reconcileEmbeddedOcclusion(); self?.layout(); self?.pageBackdrop.refresh() }
  })
  observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
   MainActor.assumeIsolated {
    guard let self, let changed = note.object as? NSWindow else { return }
    if changed === self.window { self.pageBackdrop.refresh() }
    else if changed.parent !== self.window || !TAEngineOwnsSurface(Unmanaged.passUnretained(changed).toOpaque()) { return }
    self.updateStartVisibility()
    self.reconcileEmbeddedOcclusion()
   }
  })
  for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
   observers.append(NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
    MainActor.assumeIsolated { self?.reconcileEmbeddedOcclusion(); self?.layout() }
   })
  }
  eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
   guard let self else { return event }
   if self.addressSuggestions.handle(event) { return nil }
   guard event.type == .keyDown else { return event }
   if self.isAuxiliaryWindow(event.window ?? NSApp.keyWindow) { return event }
   if event.keyCode == 53, !self.hasAttachedSheet,
      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
      let host = event.window, host === self.window || TAEngineOwnsSurface(Unmanaged.passUnretained(host).toOpaque()),
      (host.firstResponder as? NSTextView)?.hasMarkedText() != true, BrowserMotion.dismissTopPopover() {
    return nil
   }
   if event.keyCode == 53, self.isPageFullscreen {
    self.endPageFullscreen()
    return nil
   }
   guard let character = event.charactersIgnoringModifiers, let key = BrowserShortcut.keyCode(character) else { return event }
   var modifiers: ShortcutModifiers = []
   if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
   if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
   if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
   if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
   return self.model.handleShortcut(key: key, modifiers: modifiers) ? nil : event
  }
 }
 func updateChromePalette() {
  let palette = model.palette(for: model.interfaceTheme == "dark" ? .dark : .light)
  let color = NSColor(palette.bar.color)
  window.backgroundColor = color
  pageBackdrop.setTint(color, opacity: palette.tintOpacity)
 }
 func updateAppearance() {
  window.appearance = model.preferences.theme.darkAppearance.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
  updateChromePalette()
  for panel in [model.settingsWindow, taskManager.window, screenshotEditor.window] { panel?.appearance = window.appearance }
  TAEngineSetDeveloperTheme(model.interfaceTheme == "dark")
  internalPages.refreshAll()
 }
 func showBrowser(activate: Bool = false) {
  if NSApp.isHidden { NSApp.unhideWithoutActivation() }
  window.deminiaturize(nil); window.makeKeyAndOrderFront(nil)
  reconcileEmbeddedOcclusion()
  model.select(model.selected)
  if activate { NSApp.activate() }
 }
 func windowDidMiniaturize(_ notification: Notification) {
  miniAppMotion.reset()
  finishRailMotion(at: model.miniAppRailVisible ? railWidth : 0)
  TAEngineHideEmbeddedSurfaces()
  updateStartVisibility()
 }
 func windowDidResignKey(_ notification: Notification) { addressSuggestions.dismiss() }
 func windowDidDeminiaturize(_ notification: Notification) { reconcileEmbeddedOcclusion(); layout() }
 private var hasExposedBrowserSurface: Bool {
  if window.occlusionState.contains(.visible) { return true }
  return (window.childWindows ?? []).contains { child in
   child.isVisible && child.occlusionState.contains(.visible) && TAEngineOwnsSurface(Unmanaged.passUnretained(child).toOpaque())
  }
 }
 private func reconcileEmbeddedOcclusion() {
  if NSApp.isHidden {
   occlusionCheck?.cancel(); occlusionCheck = nil
   if !embeddedOccluded { embeddedOccluded = true; TAEngineSetEmbeddedOcclusion(true) }
   return
  }
  // A native fullscreen animation temporarily occludes the parent and its
  // children. Hiding/showing a CEF child on that signal can start a second
  // AppKit fullscreen transition on its borderless frame.
  guard fullscreenTransition == nil else { occlusionCheck?.cancel(); occlusionCheck = nil; return }
  if !window.isVisible || window.isMiniaturized || hasExposedBrowserSurface {
   occlusionCheck?.cancel(); occlusionCheck = nil
   if embeddedOccluded && window.isVisible && !window.isMiniaturized {
    embeddedOccluded = false; TAEngineSetEmbeddedOcclusion(false); layout()
   }
   return
  }
  guard !embeddedOccluded, occlusionCheck == nil else { return }
  // AppKit can report the parent and its child surfaces on separate turns.
  occlusionCheck = Task { [weak self] in
   try? await Task.sleep(for: .milliseconds(150))
   guard !Task.isCancelled, let self else { return }
   self.occlusionCheck = nil
   guard self.fullscreenTransition == nil, self.window.isVisible, !self.window.isMiniaturized, !self.hasExposedBrowserSurface else { return }
   self.embeddedOccluded = true; TAEngineSetEmbeddedOcclusion(true)
  }
 }
 private var wallpaperTimer: Timer?
 private var displayedWallpaper: URL?
 func refreshWallpaper(reload: Bool = false) {
  let prefs = model.preferences
  let now = Date()
  let builtin = prefs.wallpaper.isEmpty
  let name = prefs.wallpaperPreset.resource(season: prefs.wallpaperSeason, date: now)
  let url = builtin ? WallpaperImage.url(named: name) : URL(fileURLWithPath: prefs.wallpaper)
  if reload || url != displayedWallpaper || model.startPageWallpaper == nil {
   let selected = url.flatMap { NSImage(contentsOf: $0) }
   let fallback = selected ?? WallpaperImage.url(named: "summer-day").flatMap { NSImage(contentsOf: $0) }
   if let image = fallback?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
    if model.startPageVisible && model.startPageWallpaper != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
     let fade = CATransition()
     fade.type = .fade
     fade.duration = 0.45
     wallpaper.layer?.add(fade, forKey: "wallpaper")
    }
    wallpaper.layer?.contents = image
    model.startPageWallpaper = image
    displayedWallpaper = url
   }
  }
  shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(prefs.shade).cgColor
  model.startPageDarkInk = WallpaperImage.clockNeedsDarkInk(model.startPageWallpaper, shade: prefs.shade)
  wallpaperTimer?.invalidate()
  wallpaperTimer = nil
  if builtin, let next = prefs.wallpaperPreset.nextChange(after: now, season: prefs.wallpaperSeason) {
   let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
    MainActor.assumeIsolated { self?.refreshWallpaper() }
   }
   RunLoop.main.add(timer, forMode: .common)
   wallpaperTimer = timer
  }
 }
 func updateStartVisibility() {
  let onScreen = windowIsShown
  if onScreen {
   if windowHiddenAt != nil, let current = model.current { model.resumeMemoryPage(current) }
   windowHiddenAt = nil
  } else if windowHiddenAt == nil {
   windowHiddenAt = Date()
  }
  model.setPageTranslationExposed(onScreen && hasExposedBrowserSurface)
  let visible = onScreen && !isPageFullscreen && model.current?.isNewTab == true && model.current?.blockedHost == nil && window.occlusionState.contains(.visible)
  if model.startPageVisible != visible { model.startPageVisible = visible }
 }
 // Sample one spring for both the rail and the native page edge. Reversing
 // a click starts from the actual displayed width, even halfway through.
 private func updateRailMotion() {
  let visible = model.miniAppRailVisible
  let target = visible ? railWidth : 0
  let previous = railTarget
  railTarget = (model.profile, visible)
  guard previous?.profile == model.profile, windowIsShown, !isPageFullscreen,
        !model.isTransitioning, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
   finishRailMotion(at: target)
   return
  }
  guard previous?.visible != visible else { return }
  railStart = (CACurrentMediaTime(), railExtent)
  if railDisplayLink == nil {
   let link = window.displayLink(target: self, selector: #selector(stepRail(_:)))
   railDisplayLink = link
   link.add(to: .main, forMode: .common)
  }
 }
 private func finishRailMotion(at width: CGFloat) {
  railDisplayLink?.invalidate()
  railDisplayLink = nil
  railStart = nil
  railExtent = width
 }
 @objc private func stepRail(_ link: CADisplayLink) {
  guard let start = railStart, link === railDisplayLink else { return }
  let elapsed = max(0, link.targetTimestamp - start.time)
  let target = model.miniAppRailVisible ? railWidth : 0
  let value = BrowserMotion.spring.value(fromValue: start.width, toValue: target, initialVelocity: 0, time: elapsed)
  if elapsed >= BrowserMotion.spring.settlingDuration || (target == 0 && value <= 0) {
   finishRailMotion(at: target)
  } else {
   let scale = window.backingScaleFactor
   let next = (value * scale).rounded() / scale
   guard next != railExtent else { return }
   railExtent = next
  }
  layout()
 }

 // Chromium surfaces are child windows. Float the same rail above them without
 // changing the web viewport, the active tab or the keyboard focus.
 private func positionMiniAppRail(in root: NSView, height: CGFloat) {
  let bounds = NSRect(x: 0, y: 0, width: railWidth, height: max(1, height))
  let frame = bounds.offsetBy(dx: railExtent - railWidth, dy: 0)
  guard railOverlaysPage, windowIsShown, !isPageFullscreen else {
   if let panel = noticePanel {
    noticePanel = nil
    window.removeChildWindow(panel)
    panel.orderOut(nil)
    appRail.removeFromSuperview()
    root.addSubview(appRail)
   }
   appRail.isHidden = railExtent == 0 || isPageFullscreen
   appRail.frame = frame
   return
  }
  let target = window.convertToScreen(root.convert(bounds, to: nil))
  let panel = noticePanel ?? MiniAppNoticePanel(frame: target)
  panel.appearance = window.appearance
  if panel.frame != target { panel.setFrame(target, display: true) }
  appRail.isHidden = false
  appRail.frame = frame
  if noticePanel == nil {
   noticePanel = panel
   appRail.removeFromSuperview()
   appRail.wantsLayer = true
   panel.contentView?.addSubview(appRail)
   window.addChildWindow(panel, ordered: .above)
  }
  if let surface = window.childWindows?.last(where: { $0.isVisible && TAEngineOwnsSurface(Unmanaged.passUnretained($0).toOpaque()) }) {
   panel.order(.above, relativeTo: surface.windowNumber)
  }
 }
 func layout() {
  updateStartVisibility()
  findController?.validate()
  guard let root = window.contentView else { return }
  updateRailMotion()
  let rail = appRailWidth
  let tabSidebar = tabSidebarWidth
  let leftID = model.leftMiniAppID, rightID = model.rightMiniAppID
  let hasPanel = leftID != nil || rightID != nil
  // Keep both websites usable when the tab sidebar and an auxiliary page are
  // open together. Release this constraint as soon as either panel closes.
  // Spring overshoot must never resize the browser window.
  let reserved = model.miniApps.showRail ? railWidth : 0
  let minimumWidth = max(760, reserved + tabSidebar + (hasPanel ? CGFloat(MiniApp.minimumWidth) + minimumPageWidth : 0))
  let minimum = NSSize(width: minimumWidth, height: 540)
  if window.minSize != minimum { window.minSize = minimum }
  if root.bounds.width < minimumWidth, !isPageFullscreen,
     !window.styleMask.contains(.fullScreen), fullscreenTransition == nil {
   var frame = window.frame; frame.size.width += minimumWidth - root.bounds.width
   window.setFrame(frame, display: true)
  }
  let b = root.bounds, width = b.width, height = b.height
  if model.windowWidth != width { model.windowWidth = width }
  if let fullscreen = pageFullscreen, isVisiblePage(fullscreen) {
   miniAppMotion.reset()
   positionMiniAppRail(in: root, height: height)
   for view in [toolbar, newtab, sidebar, appRail, leftDivider, rightDivider] as [NSView] { view.isHidden = true }
   auxiliaryThreatWarning?.isHidden = true
   pageBacking.frame = b; pageBacking.isHidden = false
   wallpaper.isHidden = true; shade.isHidden = true
   pageBackdrop.layout(page: b, enabled: false)
   visibleLeftPanelWidth = 0; visibleRightPanelWidth = 0
   let rect = window.convertToScreen(root.convert(b, to: nil))
   for instance in model.liveInstances where instance.id != model.engineControlID {
    TAEnginePlace(instance.id, rect.minX, rect.minY, rect.width, rect.height, instance == fullscreen)
   }
   return
  }
  if pageFullscreen != nil { endPageFullscreen(); return }
  toolbar.isHidden = false
  let top = CGFloat(model.chromeHeight)
  toolbar.frame = NSRect(x: 0, y: height - top, width: width, height: top)
  let pane = (leftID ?? rightID).flatMap { id -> MiniAppMotion.Pane? in
   let page = model.chatOpen ? model.chatPanelInstance.id : model.miniAppPages[id]?.id
   return page.map { .init(page: $0, button: rightID != nil ? .assistant : .site(id)) }
  }
  miniAppMotion.update(pane, in: window,
                       animate: windowIsShown && !model.closing && !model.isTransitioning && fullscreenTransition == nil,
                       hidingRail: !model.miniApps.showRail)
  let panelLimit = maximumPanelWidth(in: width)
  func panelWidth(_ id: String?) -> CGFloat {
   guard let id else { return 0 }
   let preferred = id == AssistantPreset.chatgpt.id ? model.miniApps.chatWidth : model.activeMiniApp?.width ?? 400
   return min(CGFloat(MiniApp.panelWidth(preferred)), panelLimit)
  }
  let miniWidth = panelWidth(leftID)
  let left: CGFloat = rail + miniWidth + tabSidebar
  let right = panelWidth(rightID)
  visibleLeftPanelWidth = miniWidth; visibleRightPanelWidth = right
  let content = NSRect(x: left, y: 0, width: max(1, width - left - right), height: max(1, height - top))
  let mainBlocked = model.current?.blockedHost != nil
  let startPage = model.current?.isNewTab == true && !mainBlocked
  wallpaper.isHidden = !startPage; shade.isHidden = !startPage
  let blur = model.usesPanelBlur(reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
  if startPage {
   wallpaper.frame = blur ? b : content
   shade.frame = wallpaper.frame
  }
  pageBackdrop.layout(page: content, enabled: blur)
  pageBacking.frame = content; pageBacking.isHidden = startPage || mainBlocked
  newtab.frame = content; newtab.isHidden = !startPage && !mainBlocked
  leftDivider.isHidden = miniWidth == 0; leftDivider.frame = NSRect(x: rail + miniWidth - dividerWidth, y: 0, width: dividerWidth, height: height - top)
  rightDivider.isHidden = right == 0; rightDivider.frame = NSRect(x: width - right, y: 0, width: dividerWidth, height: height - top)
  sidebar.isHidden = !model.preferences.sidebar; sidebar.frame = NSRect(x: rail + miniWidth, y: 0, width: tabSidebar, height: height - top)
  let screen = root.convert(content, to: nil); let rect = window.convertToScreen(screen)
  for t in model.tabs where t.live { TAEnginePlace(t.id, rect.minX, rect.minY, rect.width, rect.height, t.id == model.selected && !t.isNewTab && !mainBlocked) }
  let leftPanel = NSRect(x: rail, y: 0, width: max(1, miniWidth - dividerWidth), height: max(1, height - top))
  let rightPanel = NSRect(x: width - right + dividerWidth, y: 0, width: max(1, right - dividerWidth), height: max(1, height - top))
  for (id, page) in model.miniAppPages where page.live {
   if id == leftID || id == rightID {
    let panel = window.convertToScreen(root.convert(id == rightID ? rightPanel : leftPanel, to: nil))
    TAEnginePlace(page.id, panel.minX, panel.minY, panel.width, panel.height, page.blockedHost == nil)
   } else if id == "__writer" { TAEnginePlace(page.id, 0, 0, 1000, 800, false) }
   else { miniAppMotion.hide(page.id) }
  }
  if model.chatOpen {
   let panel = window.convertToScreen(root.convert(model.chatInMiniApp ? leftPanel : rightPanel, to: nil))
   TAEnginePlace("panel-\(model.profile)", panel.minX, panel.minY, panel.width, panel.height, model.chatBlockedHost == nil)
  } else { miniAppMotion.hide(model.chatPanelInstance.id) }
  miniAppMotion.didLayout(in: window)
  if let host = model.auxiliaryThreatHost, miniWidth > 0 || right > 0 {
   let view = ThreatWarningView(host: host) { [weak model] in model?.dismissAuxiliaryThreatWarning() }
   if let existing = auxiliaryThreatWarning {
    if existing.rootView.host != host { existing.rootView = view }
   } else {
    let hosting = NSHostingView(rootView: view)
    hosting.safeAreaRegions = []; hosting.sizingOptions = []
    root.addSubview(hosting); auxiliaryThreatWarning = hosting
   }
   auxiliaryThreatWarning?.frame = miniWidth > 0 ? leftPanel : rightPanel
   auxiliaryThreatWarning?.isHidden = false
  } else { auxiliaryThreatWarning?.isHidden = true }
  positionMiniAppRail(in: root, height: height - top)
 }
 func windowShouldClose(_ sender: NSWindow) -> Bool {
  guard !model.isTransitioning, !model.closing, model.nativeSheet == nil, !hasAttachedSheet else { return false }
  if AppConfiguration.isPrivate {
   model.quit()
   return false
  }

  model.save()
  if fullscreenTransition != nil || sender.styleMask.contains(.fullScreen) {
   // Keep the AppKit fullscreen space intact while the app is hidden.
   NSApp.hide(nil)
  } else {
   sender.orderOut(nil)
   occlusionCheck?.cancel(); occlusionCheck = nil
   embeddedOccluded = true; TAEngineSetEmbeddedOcclusion(true)
  }
  updateStartVisibility()
  return false
 }
 func showSettings() {
  if model.settingsWindow == nil {
   let settings = NSWindow.browserPanel(title: "Настройки TAIGA", size: .init(width: 1010, height: 736), on: window.screen)
   settings.identifier = .init("taiga.settings")
   settings.contentView = NSHostingView(rootView: SettingsView(model: model))
   model.settingsWindow = settings
  }
  updateAppearance(); model.settingsWindow?.showBrowserPanel()
 }
 func showBookmarks() { model.showLibrary(.bookmarks) }
 lazy var taskManager = TaskManagerController(model: model)
 func showDownloads() { model.showLibrary(.downloads) }
 private var tabGroupMenu: NSMenu?
 func buildMenu() {
  let menu = NSMenu(); let appItem = NSMenuItem(); menu.addItem(appItem); let appMenu = NSMenu(); appItem.submenu = appMenu
  appMenu.addItem(withTitle: "Настройки TAIGA…", action: #selector(settingsAction), keyEquivalent: ",").target = self
  appMenu.addItem(.separator()); appMenu.addItem(withTitle: "Скрыть TAIGA", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
  appMenu.addItem(withTitle: "Завершить TAIGA", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  let fileItem = NSMenuItem(); menu.addItem(fileItem); let file = NSMenu(title: "Файл"); fileItem.submenu = file
  file.addItem(withTitle: "Новая вкладка", action: #selector(newTabAction), keyEquivalent: "t").target = self
  let privateWindow = file.addItem(withTitle: "Новое окно инкогнито", action: #selector(privateWindowAction), keyEquivalent: "n")
  privateWindow.keyEquivalentModifierMask = [.command, .shift]; privateWindow.target = self
  let reopen = file.addItem(withTitle: "Открыть закрытую вкладку", action: #selector(reopenTabAction), keyEquivalent: "t"); reopen.keyEquivalentModifierMask = [.command, .shift]; reopen.target = self
  file.addItem(withTitle: "Открыть файл…", action: #selector(openFileAction), keyEquivalent: "o").target = self
  file.addItem(withTitle: "Закрыть", action: #selector(closeAction), keyEquivalent: "w").target = self
  file.addItem(.separator())
  file.addItem(withTitle: "Печать…", action: #selector(printAction), keyEquivalent: "p").target = self
  file.addItem(withTitle: "Сохранить страницу…", action: #selector(savePageAction), keyEquivalent: "s").target = self
  file.addItem(withTitle: "Сохранить как PDF…", action: #selector(savePDFAction), keyEquivalent: "").target = self
  let editItem = NSMenuItem(); menu.addItem(editItem); let edit = NSMenu(title: "Правка"); editItem.submenu = edit
  for (title, action, key) in [("Отменить", "undo:", "z"), ("Вырезать", "cut:", "x"), ("Копировать", "copy:", "c"), ("Вставить", "paste:", "v"), ("Выбрать всё", "selectAll:", "a")] { edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key) }
  edit.addItem(.separator()); edit.addItem(withTitle: "Найти на странице…", action: #selector(findAction), keyEquivalent: "f").target = self
  edit.addItem(withTitle: "Найти далее", action: #selector(findNextAction), keyEquivalent: "g").target = self
  let findPrevious = edit.addItem(withTitle: "Найти предыдущее", action: #selector(findPreviousAction), keyEquivalent: "g"); findPrevious.keyEquivalentModifierMask = [.command, .shift]; findPrevious.target = self
  let textEditor = edit.addItem(withTitle: "Редактировать текст…", action: #selector(textEditorAction), keyEquivalent: "e")
  textEditor.keyEquivalentModifierMask = [.command, .shift]; textEditor.target = self
  if !AppConfiguration.isDedicatedAgent {
   let passwords = edit.addItem(withTitle: "Открыть «Пароли»", action: #selector(openApplePasswordsAction), keyEquivalent: "p")
   passwords.keyEquivalentModifierMask = [.command, .option]
   passwords.target = self
  }
  let viewItem = NSMenuItem(); menu.addItem(viewItem); let view = NSMenu(title: "Вид"); viewItem.submenu = view
  for (title, action, key) in [("Увеличить", #selector(zoomInAction), "+"), ("Уменьшить", #selector(zoomOutAction), "-"), ("Фактический размер", #selector(zoomResetAction), "0")] { view.addItem(withTitle: title, action: action, keyEquivalent: key).target = self }
  let panelWidth = NSMenu(title: "Ширина панели")
  for (title, step) in [("Уже", -32), ("Шире", 32)] {
   let item = panelWidth.addItem(withTitle: title, action: #selector(adjustPanelWidthAction(_:)), keyEquivalent: "")
   item.target = self; item.tag = step
  }
  let panelWidthItem = NSMenuItem(title: panelWidth.title, action: nil, keyEquivalent: "")
  panelWidthItem.submenu = panelWidth
  view.addItem(panelWidthItem)
  view.addItem(.separator()); let fullscreen = view.addItem(withTitle: "Полноэкранный режим", action: #selector(fullscreenAction), keyEquivalent: "f"); fullscreen.keyEquivalentModifierMask = [.command, .control]; fullscreen.target = self
  view.addItem(.separator()); let developerTools = view.addItem(withTitle: "Инструменты разработчика", action: #selector(developerToolsAction), keyEquivalent: "i"); developerTools.keyEquivalentModifierMask = [.command, .option]; developerTools.target = self
  let source = view.addItem(withTitle: "Исходный код страницы", action: #selector(sourceAction), keyEquivalent: "u"); source.keyEquivalentModifierMask = [.command, .option]; source.target = self
  let reader = view.addItem(withTitle: "Режим чтения", action: #selector(readerAction), keyEquivalent: "r"); reader.keyEquivalentModifierMask = [.command, .control]; reader.target = self
  view.addItem(withTitle: "Видео в отдельном окне", action: #selector(pictureInPictureAction), keyEquivalent: "").target = self
  view.addItem(withTitle: "Скриншот всей страницы…", action: #selector(capturePageAction), keyEquivalent: "").target = self
  view.addItem(.separator()); view.addItem(withTitle: "Диспетчер задач", action: #selector(taskManagerAction), keyEquivalent: "").target = self
  let navigationItem = NSMenuItem(); menu.addItem(navigationItem)
  let navigation = NSMenu(title: "Переход"); navigationItem.submenu = navigation
  let home = navigation.addItem(withTitle: "Домашняя страница", action: #selector(homeAction), keyEquivalent: "h"); home.keyEquivalentModifierMask = [.command, .shift]; home.target = self
  for (title, action, key) in [("Назад", #selector(backAction), "["), ("Вперёд", #selector(forwardAction), "]"), ("Обновить", #selector(reloadAction), "r"), ("Открыть адрес…", #selector(focusAddressAction), "l"), ("История", #selector(historyAction), "y"), ("Загрузки", #selector(downloadsAction), "j")] { navigation.addItem(withTitle: title, action: action, keyEquivalent: key).target = self }
  let hardReload = navigation.addItem(withTitle: "Обновить без кеша", action: #selector(hardReloadAction), keyEquivalent: "r"); hardReload.keyEquivalentModifierMask = [.command, .shift]; hardReload.target = self
  navigation.addItem(withTitle: "Остановить загрузку", action: #selector(stopLoadingAction), keyEquivalent: ".").target = self
  let clearData = navigation.addItem(withTitle: "Очистить данные просмотров…", action: #selector(clearBrowsingDataAction), keyEquivalent: "\u{8}"); clearData.keyEquivalentModifierMask = [.command, .shift]; clearData.target = self
  let tabsItem = NSMenuItem(); menu.addItem(tabsItem); let tabsMenu = NSMenu(title: "Вкладки"); tabsItem.submenu = tabsMenu
  let overview = tabsMenu.addItem(withTitle: "Найти вкладку…", action: #selector(tabOverviewAction), keyEquivalent: "l"); overview.keyEquivalentModifierMask = [.command, .shift]; overview.target = self
  let newGroup = tabsMenu.addItem(withTitle: "Создать группу…", action: #selector(newGroupAction), keyEquivalent: "g"); newGroup.keyEquivalentModifierMask = [.command, .option]; newGroup.target = self
  let groupsItem = NSMenuItem(title: "Перейти к группе", action: nil, keyEquivalent: ""); tabsMenu.addItem(groupsItem)
  let groups = NSMenu(title: "Группы"); groups.delegate = self; groupsItem.submenu = groups; tabGroupMenu = groups
  tabsMenu.addItem(.separator())
  tabsMenu.addItem(withTitle: "Закрепить или открепить вкладку", action: #selector(pinTabAction), keyEquivalent: "").target = self
  tabsMenu.addItem(withTitle: "Включить или выключить звук", action: #selector(muteTabAction), keyEquivalent: "").target = self
  tabsMenu.addItem(withTitle: "Дублировать вкладку", action: #selector(duplicateTabAction), keyEquivalent: "").target = self
  tabsMenu.addItem(.separator())
  tabsMenu.addItem(withTitle: "Закрыть другие вкладки", action: #selector(closeOtherTabsAction), keyEquivalent: "").target = self
  tabsMenu.addItem(withTitle: "Закрыть вкладки справа", action: #selector(closeRightTabsAction), keyEquivalent: "").target = self
  let bookmarksItem = NSMenuItem(); menu.addItem(bookmarksItem)
  let bookmarks = NSMenu(title: "Закладки"); bookmarksItem.submenu = bookmarks
  let manager = bookmarks.addItem(withTitle: "Показать все закладки…", action: #selector(bookmarksAction), keyEquivalent: "b"); manager.keyEquivalentModifierMask = [.command, .option]; manager.target = self
  bookmarks.addItem(withTitle: "Добавить в закладки", action: #selector(bookmarkAction), keyEquivalent: "d").target = self
  let bookmarkAll = bookmarks.addItem(withTitle: "Добавить все вкладки в закладки…", action: #selector(bookmarkAllAction), keyEquivalent: "d"); bookmarkAll.keyEquivalentModifierMask = [.command, .shift]; bookmarkAll.target = self
  let bookmarkBar = bookmarks.addItem(withTitle: "Показать или скрыть панель закладок", action: #selector(bookmarkBarAction), keyEquivalent: "b"); bookmarkBar.keyEquivalentModifierMask = [.command, .shift]; bookmarkBar.target = self
  func localize(_ menu: NSMenu) {
   menu.title = BrowserUI.string(menu.title)
   for item in menu.items {
    item.title = BrowserUI.string(item.title)
    if let submenu = item.submenu { localize(submenu) }
   }
  }
  localize(menu)
  NSApp.mainMenu = menu
 }
 func menuNeedsUpdate(_ menu: NSMenu) {
  guard menu === tabGroupMenu else { return }
  menu.removeAllItems()
  let ungrouped = menu.addItem(withTitle: BrowserUI.string("Вкладки окна"), action: #selector(selectGroupAction(_:)), keyEquivalent: ""); ungrouped.target = self; ungrouped.state = model.activeGroup == nil ? .on : .off; ungrouped.representedObject = ""
  for group in model.tabGroups {
   let item = menu.addItem(withTitle: group.title, action: #selector(selectGroupAction(_:)), keyEquivalent: "")
   item.target = self; item.representedObject = group.id; item.state = model.activeGroup == group.id ? .on : .off
   if let index = model.tabGroups.firstIndex(where: { $0.id == group.id }), index < 8 {
    item.keyEquivalent = String(index + 1); item.keyEquivalentModifierMask = [.command, .option]
   }
  }
 }
 private func isVisiblePage(_ instance: BrowserInstance) -> Bool {
  if let tab = model.current, tab.live && !tab.standalone && tab.blockedHost == nil && tab.instance == instance { return true }
  if model.chatOpen && model.panelLive && model.chatBlockedHost == nil && instance == model.chatPanelInstance { return true }
  guard let id = model.visibleMiniAppID, let page = model.miniAppPages[id] else { return false }
  return page.live && page.blockedHost == nil && page.instance == instance
 }
 func pageFullscreenChanged(_ instance: BrowserInstance, active: Bool) {
  if active {
   guard pageFullscreen != instance else { return }
   guard pageFullscreen == nil, fullscreenTransition != .exiting, !model.isTransitioning,
         isVisiblePage(instance), window.attachedSheet == nil else {
    TAEngineExitPageFullscreen(instance.id)
    return
   }
   findController?.close()
   pageFullscreen = instance
   pageOwnsFullscreenSpace = !window.styleMask.contains(.fullScreen) && fullscreenTransition != .entering
   reconcilePageFullscreen()
  } else if pageFullscreen == instance {
   pageFullscreen = nil
   reconcilePageFullscreen()
  }
  layout()
 }
 func endPageFullscreen() {
  guard let owner = pageFullscreen else { return }
  pageFullscreen = nil
  if model.liveInstances.contains(owner) { TAEngineExitPageFullscreen(owner.id) }
  reconcilePageFullscreen()
  layout()
 }
 private func reconcilePageFullscreen() {
  guard pageOwnsFullscreenSpace, fullscreenTransition == nil else { return }
  let enter = pageFullscreen != nil
  if !enter { pageOwnsFullscreenSpace = false }
  setBrowserFullscreen(enter)
 }
 func setBrowserFullscreen(_ enter: Bool) {
  guard fullscreenTransition == nil, window.styleMask.contains(.fullScreen) != enter else { return }
  fullscreenTransition = enter ? .entering : .exiting
  window.makeKeyAndOrderFront(nil)
  window.toggleFullScreen(nil)
 }
 func windowWillEnterFullScreen(_ notification: Notification) { fullscreenTransition = .entering }
 func windowWillExitFullScreen(_ notification: Notification) {
  fullscreenTransition = .exiting
  pageOwnsFullscreenSpace = false
  endPageFullscreen()
 }
 func windowDidEnterFullScreen(_ notification: Notification) {
  fullscreenTransition = nil
  reconcileEmbeddedOcclusion()
  layout()
  DispatchQueue.main.async { [weak self] in self?.reconcilePageFullscreen() }
 }
 func windowDidExitFullScreen(_ notification: Notification) {
  fullscreenTransition = nil
  reconcileEmbeddedOcclusion()
  model.select(model.selected)
  layout()
 }
 func windowDidFailToEnterFullScreen(_ window: NSWindow) {
  fullscreenTransition = nil; pageOwnsFullscreenSpace = false
  endPageFullscreen()
 }
 func windowDidFailToExitFullScreen(_ window: NSWindow) { fullscreenTransition = nil }
 @objc func fullscreenAction() {
  guard canRunBrowserCommands else { return }
  findController?.close()
  setBrowserFullscreen(!window.styleMask.contains(.fullScreen))
 }
 @objc func zoomInAction() { guard canRunBrowserCommands else { return }; model.action(7) }
 @objc func zoomOutAction() { guard canRunBrowserCommands else { return }; model.action(8) }
 @objc func zoomResetAction() { guard canRunBrowserCommands else { return }; model.action(9) }
 @objc func settingsAction() { guard canRunBrowserCommands else { return }; showSettings() }
 @objc func openApplePasswordsAction() {
  let app = URL(fileURLWithPath: "/System/Applications/Passwords.app", isDirectory: true)
  if !NSWorkspace.shared.open(app) { model.status = "Не удалось открыть приложение «Пароли»." }
 }
 @objc func reopenTabAction() { guard canRunBrowserCommands else { return }; model.reopenClosedTab() }
 @objc func newTabAction() { guard canRunBrowserCommands else { return }; window.makeKeyAndOrderFront(nil); model.newTab() }
 @objc func openFileAction() {
  guard canRunBrowserCommands, !model.isTransitioning else { return }
  let panel = NSOpenPanel()
  panel.title = BrowserUI.string("Открыть в TAIGA"); panel.prompt = BrowserUI.string("Открыть")
  panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
  panel.beginSheetModal(for: window) { [weak self] response in
   guard response == .OK, let self, !self.model.isTransitioning else { return }
   for url in panel.urls { self.model.newTab(url.absoluteString) }
   self.window.makeKeyAndOrderFront(nil)
  }
 }
 @objc func focusAddressAction() { guard canRunBrowserCommands else { return }; window.makeKeyAndOrderFront(nil); NotificationCenter.default.post(name: .taigaFocusAddress, object: nil) }
 @objc func backAction() { guard canRunBrowserCommands else { return }; model.action(0) }
 @objc func forwardAction() { guard canRunBrowserCommands else { return }; model.action(1) }
 @objc func reloadAction() { guard canRunBrowserCommands else { return }; model.commandAction(2) }
 @objc func hardReloadAction() { guard canRunBrowserCommands else { return }; model.commandAction(6) }
 @objc func stopLoadingAction() { guard canRunBrowserCommands else { return }; model.commandAction(3) }
 @objc func clearBrowsingDataAction() { guard canRunBrowserCommands else { return }; model.newTab("taiga://settings/clearBrowserData") }
 @objc func printAction() { guard canRunBrowserCommands else { return }; model.commandAction(5) }
 @objc func savePageAction() { guard canRunBrowserCommands else { return }; model.capturePage(.archive) }
 @objc func savePDFAction() { guard canRunBrowserCommands else { return }; model.capturePage(.pdf) }
 @objc func sourceAction() { guard canRunBrowserCommands else { return }; model.showPageSource() }
 @objc func readerAction() { guard canRunBrowserCommands else { return }; model.toggleReader() }
 @objc func pictureInPictureAction() { guard canRunBrowserCommands else { return }; model.togglePictureInPicture() }
 @objc func capturePageAction() { guard canRunBrowserCommands else { return }; model.capturePage(.fullPage) }
 @objc func taskManagerAction() { guard canRunBrowserCommands else { return }; taskManager.show() }
 @objc func bookmarkAllAction() { guard canRunBrowserCommands else { return }; model.bookmarkOpenTabs() }
 @objc func bookmarkBarAction() { guard canRunBrowserCommands else { return }; model.preferences.showBookmarks.toggle(); model.preferencesChanged() }
 @objc func tabOverviewAction() { guard canRunBrowserCommands else { return }; NotificationCenter.default.post(name: .taigaShowTabOverview, object: model) }
 @objc func newGroupAction() { guard canRunBrowserCommands else { return }; NotificationCenter.default.post(name: .taigaNewTabGroup, object: model) }
 @objc func selectGroupAction(_ item: NSMenuItem) { guard canRunBrowserCommands else { return }; model.selectTabGroup((item.representedObject as? String).flatMap { $0.isEmpty ? nil : $0 }) }
 @objc func pinTabAction() { guard canRunBrowserCommands else { return }; model.pin(model.selected) }
 @objc func muteTabAction() { guard canRunBrowserCommands else { return }; model.toggleTabSound(model.selected) }
 @objc func duplicateTabAction() { guard canRunBrowserCommands, let current = model.current else { return }; model.newTab(current.url) }
 @objc func closeOtherTabsAction() { guard canRunBrowserCommands else { return }; model.closeOtherTabs(keeping: model.selected) }
 @objc func closeRightTabsAction() { guard canRunBrowserCommands else { return }; model.closeTabsToRight(of: model.selected) }
 @objc func developerToolsAction() { guard canRunBrowserCommands else { return }; model.commandAction(4) }
 @objc func findAction() { guard canRunBrowserCommands else { return }; if findController == nil { findController = FindController(model: model) }; findController?.show() }
 @objc func findNextAction() { advanceFind(forward: true) }
 @objc func findPreviousAction() { advanceFind(forward: false) }
 private func advanceFind(forward: Bool) {
  guard canRunBrowserCommands else { return }
  guard let findController, !findController.query.isEmpty else { findAction(); return }
  findController.show(); findController.search(next: true, forward: forward)
 }
 @objc func historyAction() { guard canRunBrowserCommands else { return }; model.showLibrary(.history) }
 @objc func downloadsAction() { guard canRunBrowserCommands else { return }; showDownloads() }
 @objc func bookmarksAction() { guard canRunBrowserCommands else { return }; showBookmarks() }
 @objc func homeAction() { guard canRunBrowserCommands else { return }; model.openHomePage() }
 @objc func bookmarkAction() { guard canRunBrowserCommands else { return }; model.bookmark() }
 private func isAuxiliaryWindow(_ candidate: NSWindow?) -> Bool {
  guard let candidate else { return false }
  return candidate === model.settingsWindow ||
   ["taiga.developer-tools", "taiga.task-manager", "taiga.screenshot"].contains(candidate.identifier?.rawValue ?? "")
 }
 var canRunBrowserCommands: Bool { !isAuxiliaryWindow(NSApp.keyWindow) && model.nativeSheet == nil && !hasAttachedSheet }
 private func maximumPanelWidth(in windowWidth: CGFloat) -> CGFloat {
  CGFloat(MiniApp.panelWidth(Double(windowWidth - appRailWidth - tabSidebarWidth - minimumPageWidth)))
 }
 private func panelWidthAdjustment(by step: Int) -> (id: String, width: Double)? {
  guard canRunBrowserCommands, window.isVisible, !isPageFullscreen, fullscreenTransition == nil,
        !model.isTransitioning, !model.closing, let root = window.contentView else { return nil }
  let id: String, current: CGFloat
  if visibleLeftPanelWidth > 0, let leftID = model.leftMiniAppID {
   id = leftID; current = visibleLeftPanelWidth
  } else if visibleRightPanelWidth > 0, let rightID = model.rightMiniAppID {
   id = rightID; current = visibleRightPanelWidth
  } else { return nil }
  let width = min(MiniApp.panelWidth(Double(current) + Double(step)), Double(maximumPanelWidth(in: root.bounds.width)))
  return width == Double(current) ? nil : (id, width)
 }
 @objc func adjustPanelWidthAction(_ sender: NSMenuItem) {
  guard let adjustment = panelWidthAdjustment(by: sender.tag) else { return }
  do { try model.resizeMiniApp(adjustment.id, width: adjustment.width) }
  catch { model.status = error.localizedDescription }
 }
 func validateMenuItem(_ item: NSMenuItem) -> Bool {
  if item.action == #selector(closeAction) { return true }
  if item.action == #selector(developerToolsAction) { return canRunBrowserCommands && model.current?.live == true }
  if item.action == #selector(adjustPanelWidthAction(_:)) { return panelWidthAdjustment(by: item.tag) != nil }
  return canRunBrowserCommands
 }
 var hasAttachedSheet: Bool { NSApp.keyWindow?.sheetParent != nil || NSApp.modalWindow != nil || window.attachedSheet != nil || model.settingsWindow?.attachedSheet != nil }
 func cancelAttachedSheet() {
  if let nativeSheet = model.nativeSheet { nativeSheet.dismiss(); return }
  if let panel = NSApp.keyWindow as? NSSavePanel { panel.cancel(nil); return }
  if let sheet = NSApp.keyWindow, let parent = sheet.sheetParent { parent.endSheet(sheet, returnCode: .cancel) }
 }
 @objc func closeAction() {
  if model.nativeSheet != nil || hasAttachedSheet { cancelAttachedSheet(); return }
  if findController?.isKeyWindow == true { findController?.close() }
  else if model.settingsWindow?.isKeyWindow == true { model.settingsWindow?.hideBrowserPanel() }
  else if model.library != nil, !isAuxiliaryWindow(NSApp.keyWindow) { model.dismissLibrary() }
  else if let key = NSApp.keyWindow, key != window, !TAEngineOwnsSurface(Unmanaged.passUnretained(key).toOpaque()) {
   if key.styleMask.contains(.closable) { key.performClose(nil) }
   else {
    // NativeWidgetMacNSWindow.performClose forwards non-closable dialogs to
    // the parent browser. close() tears down only this native widget through
    // Chromium's normal OnWindowWillClose path. Defer past menu key dispatch.
    DispatchQueue.main.async { [weak key] in
     guard let key, key.isVisible else { return }
     key.close()
    }
   }
  }
  else if !model.closeFocusedAuxiliary() { model.close(model.selected) }
 }
}
@MainActor var appModel: BrowserModel?
@_cdecl("TAInstall") func install(_ pointer: UnsafeMutableRawPointer?) {
 MainActor.assumeIsolated {
  guard let pointer else { return }; let window = Unmanaged<NSWindow>.fromOpaque(pointer).takeUnretainedValue(); let model = BrowserModel(); appModel = model; let coordinator = WindowCoordinator(window: window, model: model); model.coordinator = coordinator; model.start()
 }
}
@_cdecl("TAEvent") func receive(_ value: UnsafePointer<CChar>?) {
 guard let value, let event = try? JSONSerialization.jsonObject(with: Data(String(cString: value).utf8)) as? [String: Any] else { return }
 MainActor.assumeIsolated { if event["event"] as? String == "find_result" { appModel?.coordinator?.findController?.receive(event) } else { appModel?.receive(event); appModel?.coordinator?.pageBackdrop.observe(event) } }
}
@_cdecl("TAWantsQuit") func wantsQuit() { MainActor.assumeIsolated { appModel?.quit() } }

@_cdecl("TAWillExit") func willExit() { MainActor.assumeIsolated { appModel?.didExit() } }

@_cdecl("TAHandleKey") func handleKey(_ key: Int32, _ modifiers: Int32) -> Bool {
 MainActor.assumeIsolated { appModel?.handleShortcut(key: Int(key), modifiers: .init(rawValue: Int(modifiers))) ?? false }
}
