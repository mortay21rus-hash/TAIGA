import SwiftUI

private extension LibrarySection {
 var title: LocalizedStringKey {
  switch self {
  case .downloads: "Загрузки"
  case .history: "История"
  case .bookmarks: "Закладки"
  }
 }
 var symbol: String {
  switch self {
  case .downloads: "arrow.down.circle"
  case .history: "clock"
  case .bookmarks: "star"
  }
 }
}

/// Each button owns its popover. A late dismissal from another button must
/// not close the new presentation, even when both buttons show the same list.
struct LibraryButton: View {
 let model: BrowserModel
 let section: LibrarySection
 let anchor: LibraryPopover.Anchor
 @Environment(\.browserSymbolColor) private var symbolColor

 var body: some View {
  let target = LibraryPopover(section: section, anchor: anchor)
  let presented = Binding(
   get: { model.library == target },
   set: { shown in
    if shown { model.showLibrary(section, from: anchor) }
    else if model.library == target { model.dismissLibrary() }
   }
  )
  Button { presented.wrappedValue.toggle() } label: {
   Group {
    if section == .downloads && anchor == .toolbar {
     DownloadsProgressIcon(model: model)
    } else {
     Image(systemName: section.symbol).font(.system(size: 15, weight: .medium))
    }
   }
   .foregroundStyle(symbolColor)
   .frame(width: 30, height: 30)
   .background(model.library == target ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 9))
   .contentShape(.rect)
  }
  .buttonStyle(.plain)
  .accessibilityLabel(section.title)
  .accessibilityIdentifier("library.\(anchor.rawValue).\(section.rawValue)")
  .help(section.title)
  .springPopover(isPresented: presented, arrowEdge: anchor == .rail ? .leading : .top) {
   Group {
    switch section {
    case .downloads: DownloadsView(model: model)
    case .history: HistoryPanelView(model: model)
    case .bookmarks: BookmarksView(model: model)
    }
   }
   .padding(14)
   .frame(width: section == .bookmarks ? 454 : 418, height: panelHeight)
   .panelBackground()
   .onExitCommand { presented.wrappedValue = false }
  }
 }

 private var panelHeight: CGFloat {
  switch section {
  case .downloads:
   let rows = min(model.downloads.count, 5)
   return max(294, 164 + CGFloat(rows) * 62)
  case .history: return 448
  case .bookmarks: return 464
  }
 }
}

struct LibraryCloseButton: View {
 let model: BrowserModel
 var body: some View {
  Button { model.dismissLibrary() } label: {
   Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(.secondary)
    .frame(width: 24, height: 24).contentShape(.rect)
  }.buttonStyle(.plain).help("Закрыть").accessibilityLabel("Закрыть").accessibilityIdentifier("library.close")
 }
}
