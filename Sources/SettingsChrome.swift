import SwiftUI

private extension SettingsPage {
 var color: Color {
  switch self {
  case .general: .gray
  case .appearance: .pink
  case .tabs: .blue
  case .search: .teal
  case .sites: .cyan
  case .privacy: .green
  case .downloads: .blue
  case .translation: .indigo
  case .extensions: .orange
  case .data: .teal
  case .developer: .gray
  case .agent: .purple
  case .about: .mint
  }
 }
}

struct SettingsChrome<Content: View>: View {
 let pages: [SettingsPage]
 @Binding var page: SettingsPage?
 @Binding var query: String
 @Binding var theme: BrowserTheme
 let showColors: () -> Void
 @ViewBuilder let content: Content
 @State private var sidebarVisible = true
 @FocusState private var searching: Bool
 @Environment(\.accessibilityReduceMotion) private var reduceMotion
 private var selected: SettingsPage { page ?? .general }

 var body: some View {
  HStack(alignment: .top, spacing: 0) {
   if sidebarVisible {
    sidebar.transition(.move(edge: .leading).combined(with: .opacity))
   }
   VStack(spacing: 0) {
    HStack(spacing: 14) {
     if !sidebarVisible {
      sidebarButton.buttonStyle(.glass)
      findButton.buttonStyle(.glass).controlSize(.large)
     }
     Text(pages.isEmpty ? BrowserUI.string("Поиск") : selected.title)
      .font(.system(size: 31, weight: .bold)).tracking(-0.7)
      .lineLimit(1).minimumScaleFactor(0.7)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("settings.title")
     Spacer(minLength: 0)
     SettingsThemeControl(theme: $theme, showColors: showColors)
    }
    .frame(maxWidth: 842).frame(maxWidth: .infinity)
    .padding(.horizontal, 28).frame(height: 76)
    if pages.isEmpty {
     VStack(spacing: 10) {
      Image(systemName: "magnifyingglass").font(.largeTitle).accessibilityHidden(true)
      Text("Раздел не найден").font(.title2.bold())
      Text("Проверь написание или введи другое слово.")
      Button("Показать все разделы") { query = "" }.buttonStyle(.glass).padding(.top, 8)
     }
     .padding(28).frame(maxWidth: 500)
     .panelSurface(radius: 24)
     .padding(.horizontal, 24).padding(.bottom, 20)
    } else {
     ScrollView {
      VStack(spacing: 18) {
       ForEach(sections: content) { section in
        SettingsGroup(section: section)
       }
      }
      .frame(maxWidth: 850).frame(maxWidth: .infinity)
      .padding(.horizontal, 24).padding(.top, 4).padding(.bottom, 24)
     }
     .toggleStyle(.switch)
     .labeledContentStyle(SettingsPair())
     .id(selected)
    }
   }
  }
  .padding(.leading, 14).padding(.top, 36)
  .panelBackground()
  .ignoresSafeArea(.container, edges: .top)
  .frame(minWidth: 800, minHeight: 550)
 }

 private var sidebar: some View {
  VStack(spacing: 11) {
   HStack {
    Text("Настройки").font(.system(size: 19, weight: .bold))
    Spacer()
    sidebarButton.buttonStyle(.plain)
   }.padding(.horizontal, 9).padding(.top, 6)
   HStack(spacing: 7) {
    findButton.buttonStyle(.plain)
    TextField("Найти раздел", text: $query).textFieldStyle(.plain)
     .focused($searching).accessibilityIdentifier("settings.search")
     .onSubmit { searching = false }
     .onExitCommand { query = ""; searching = false }
    if !query.isEmpty {
     Button("Очистить поиск", systemImage: "xmark.circle.fill") { query = ""; searching = true }
      .labelStyle(.iconOnly).buttonStyle(.plain)
    }
   }
   .padding(.horizontal, 10).frame(height: 33)
   .background(.primary.opacity(0.11), in: .capsule)
   .overlay { Capsule().strokeBorder(.primary.opacity(0.10), lineWidth: 0.75).allowsHitTesting(false) }
   .contentShape(.capsule)
   .simultaneousGesture(TapGesture().onEnded { searching = true })
   .overlay { if searching { Capsule().strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false) } }
   ScrollViewReader { reader in
    ScrollView {
     VStack(spacing: 2) {
      ForEach(pages) { item in
       if query.isEmpty && [.sites, .extensions, .about].contains(item) {
        Divider().padding(.horizontal, 8).padding(.vertical, 6)
       }
       SettingsDestination(item: item, selected: page == item) {
        searching = false
        page = item
       }.id(item)
      }
     }
    }
    .onChange(of: page, initial: true) { _, value in
     if let value { reader.scrollTo(value) }
    }
    .onMoveCommand { direction in
     guard !searching, let page, let i = pages.firstIndex(of: page) else { return }
     if direction == .up && i > 0 { self.page = pages[i - 1] }
     if direction == .down && i + 1 < pages.count { self.page = pages[i + 1] }
    }
   }
  }
  .padding(12)
  .frame(width: 254)
  .panelSurface(radius: 26)
  .padding(.bottom, 14)
 }

 private var sidebarButton: some View {
  let title = sidebarVisible ? "Скрыть разделы" : "Показать разделы"
  return Button {
   withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { sidebarVisible.toggle() }
  } label: {
   Image(systemName: "sidebar.left").frame(width: 24, height: 24).contentShape(.rect)
  }.help(BrowserUI.string(title)).accessibilityLabel(BrowserUI.string(title)).accessibilityIdentifier("settings.sidebar")
 }

 private var findButton: some View {
  Button {
   sidebarVisible = true
   searching = true
  } label: {
   Image(systemName: "magnifyingglass").foregroundStyle(.primary.opacity(0.85))
  }
  .keyboardShortcut("f", modifiers: .command)
  .help("Найти раздел (⌘F)").accessibilityLabel("Найти раздел")
 }
}

private struct SettingsDestination: View {
 let item: SettingsPage
 let selected: Bool
 let action: () -> Void
 @State private var hovered = false

 var body: some View {
  Button(action: action) {
   HStack(spacing: 10) {
    Image(systemName: item.symbol)
     .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
     .frame(width: 24, height: 24)
     .background(item.color.gradient, in: .rect(cornerRadius: 7))
     .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.23), lineWidth: 0.75) }
    Text(item.title).font(.system(size: 14, weight: selected ? .semibold : .medium))
    Spacer(minLength: 0)
   }
   .padding(.horizontal, 9).frame(minHeight: 37)
   .background {
    if selected {
     RoundedRectangle(cornerRadius: 13).fill(.tint.opacity(0.24))
      .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.tint.opacity(0.52), lineWidth: 0.75) }
    } else if hovered {
     RoundedRectangle(cornerRadius: 13).fill(.primary.opacity(0.08))
    }
   }
   .contentShape(.rect(cornerRadius: 12))
  }
  .buttonStyle(.plain)
  .onHover { hovered = $0 }
  .accessibilityLabel(item.title)
  .accessibilityAddTraits(selected ? .isSelected : [])
  .accessibilityIdentifier("settings.page." + item.rawValue)
 }
}

private struct SettingsThemeControl: View {
 @Binding var theme: BrowserTheme
 let showColors: () -> Void
 var body: some View {
  HStack(spacing: 2) {
   choice(.system, "Как в системе", "circle.lefthalf.filled")
   choice(.light, "Светлая", "sun.max.fill")
   choice(.dark, "Тёмная", "moon.fill")
   Button(action: showColors) {
    Image(systemName: "paintpalette.fill").font(.system(size: 17))
     .symbolRenderingMode(.multicolor)
     .frame(width: 37, height: 30)
     .background(theme.isColored ? Color.accentColor.opacity(0.25) : .clear, in: .capsule)
     .contentShape(.capsule)
   }
   .buttonStyle(.plain).help("Цветовая схема").accessibilityLabel("Цветовая схема")
   .accessibilityAddTraits(theme.isColored ? .isSelected : [])
   .accessibilityIdentifier("settings.theme.palette")
  }
  .padding(4).panelSurface(radius: 22)
  .accessibilityElement(children: .contain).accessibilityLabel("Тема")
 }

 private func choice(_ value: BrowserTheme, _ title: String, _ icon: String) -> some View {
  Button { theme = value } label: {
   Image(systemName: icon).font(.system(size: 15, weight: .medium))
    .frame(width: 37, height: 30)
    .foregroundStyle(theme == value ? Color.white : Color.primary)
    .background(theme == value ? Color.accentColor : Color.clear, in: .capsule)
    .contentShape(.capsule)
  }
  .buttonStyle(.plain).help(BrowserUI.string(title)).accessibilityLabel(BrowserUI.string(title))
  .accessibilityIdentifier("settings.theme." + value.rawValue)
  .accessibilityAddTraits(theme == value ? .isSelected : [])
 }
}

private struct SettingsPair: LabeledContentStyle {
 func makeBody(configuration: Configuration) -> some View {
  HStack(spacing: 12) {
   configuration.label
   Spacer(minLength: 0)
   configuration.content
  }
 }
}

private struct SettingsGroup: View {
 let section: SectionConfiguration

 var body: some View {
  VStack(alignment: .leading, spacing: 0) {
   if !section.header.isEmpty {
    section.header.font(.system(size: 17, weight: .semibold))
     .accessibilityAddTraits(.isHeader)
     .padding(.top, 8).padding(.bottom, 7)
   }
   ForEach(section.content) { row in
    if row.id != section.content.first?.id { Divider() }
    row.frame(maxWidth: .infinity, alignment: .leading)
     .padding(.vertical, 10)
   }
   section.footer
  }
  .font(.system(size: 14))
  .frame(maxWidth: .infinity, alignment: .leading)
  .padding(.horizontal, 20).padding(.vertical, 12)
  .panelSurface(radius: 24)
 }
}
