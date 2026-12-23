import SwiftUI

/// Browser dropdowns share native popover placement and keyboard dismissal.
/// Context menus and the macOS menu bar remain owned by AppKit.
struct SpringMenu<Label: View, Items: View>: View {
 @State private var open = false
 private let width: CGFloat
 private let items: (@escaping () -> Void) -> Items
 private let label: () -> Label

 init(width: CGFloat = 254, @ViewBuilder content: @escaping (@escaping () -> Void) -> Items,
      @ViewBuilder label: @escaping () -> Label) {
  self.width = width
  self.items = content
  self.label = label
 }

 private var rows: some View {
  // Dismiss in the action itself. Accessibility activation can bypass a
  // primitive button style and invoke the underlying Button directly.
  VStack(alignment: .leading, spacing: 2) {
   items { open = false }
  }
  .labelStyle(.titleAndIcon)
  .buttonStyle(MenuActionStyle())
  .font(.system(size: 13))
  .padding(8)
 }

 var body: some View {
  Button { open.toggle() } label: { label().contentShape(.rect) }
   .buttonStyle(.plain)
   .springPopover(isPresented: $open) {
    ViewThatFits(in: .vertical) {
     rows.fixedSize(horizontal: false, vertical: true)
     ScrollView { rows }
    }
    .frame(width: width)
    .frame(maxHeight: 610)
    .panelBackground()
    .onExitCommand { open = false }
   }
 }
}

private struct MenuActionStyle: ButtonStyle {
 @Environment(\.isEnabled) private var enabled
 @State private var hovered = false

 func makeBody(configuration: Configuration) -> some View {
  configuration.label
   .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
   .multilineTextAlignment(.leading)
   .padding(.horizontal, 10)
   .padding(.vertical, 4)
   .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
   .contentShape(.rect)
   .background((hovered || configuration.isPressed) && enabled ? Color.accentColor.opacity(0.17) : .clear,
               in: .rect(cornerRadius: 8))
   .opacity(enabled ? 1 : 0.45)
   .onHover { hovered = $0 }
 }
}
