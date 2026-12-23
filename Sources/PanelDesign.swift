import AppKit
import SwiftUI

/// Browser tools have their own quiet background. Nothing from a page or
/// a user's wallpaper is sampled or retained in these views.
struct PanelBackdrop: View {
 @Environment(\.colorScheme) private var scheme
 @Environment(\.accessibilityReduceTransparency) private var reduced
 @Environment(\.colorSchemeContrast) private var contrast

 var body: some View {
  let dark = scheme == .dark
  ZStack {
   Color(nsColor: .windowBackgroundColor)
   if !reduced && contrast != .increased {
    LinearGradient(colors: dark
     ? [Color(red: 0.105, green: 0.117, blue: 0.15), Color(red: 0.055, green: 0.065, blue: 0.084)]
     : [Color(red: 0.94, green: 0.95, blue: 0.98), Color(red: 0.985, green: 0.985, blue: 0.995)],
     startPoint: .top, endPoint: .bottom)
    EllipticalGradient(colors: [.cyan.opacity(dark ? 0.21 : 0.15), .clear],
                       center: .topTrailing, endRadiusFraction: 0.73)
    EllipticalGradient(colors: [.indigo.opacity(dark ? 0.19 : 0.13), .clear],
                       center: .bottomLeading, endRadiusFraction: 0.78)
   }
  }
  .allowsHitTesting(false)
  .accessibilityHidden(true)
 }
}

private struct PanelSurface: ViewModifier {
 let radius: CGFloat
 @Environment(\.accessibilityReduceTransparency) private var reduced
 @Environment(\.colorSchemeContrast) private var contrast

 func body(content: Content) -> some View {
  let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
  if reduced || contrast == .increased {
   content.background(Color(nsColor: .controlBackgroundColor), in: shape)
    .overlay { shape.strokeBorder(.primary.opacity(0.25)).allowsHitTesting(false) }
  } else {
   // Keep the text outside the vibrancy mask. It stays legible when AppKit
   // draws the departing panel without a live glass backdrop.
   content.background { Color.clear.glassEffect(.regular, in: shape) }
  }
 }
}

extension View {
 func panelSurface(radius: CGFloat = 22) -> some View {
  modifier(PanelSurface(radius: radius))
 }

 func panelBackground() -> some View {
  background { PanelBackdrop().ignoresSafeArea() }
 }

 func panelWindowContent() -> some View {
  padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 40)
   .panelBackground()
   .ignoresSafeArea(.container, edges: .top)
 }
}

struct PanelHeading: View {
 let title: String
 let symbol: String
 let color: Color
 var compact = false

 var body: some View {
  HStack(spacing: compact ? 9 : 12) {
   Image(systemName: symbol)
    .font(.system(size: compact ? 15 : 21, weight: .semibold))
    .foregroundStyle(.white)
    .frame(width: compact ? 29 : 41, height: compact ? 29 : 41)
    .background(color.gradient, in: .rect(cornerRadius: compact ? 9 : 13))
    .overlay { RoundedRectangle(cornerRadius: compact ? 9 : 13).strokeBorder(.white.opacity(0.23), lineWidth: 0.75) }
    .accessibilityHidden(true)
   Text(BrowserUI.string(title)).font(.system(size: compact ? 17 : 27, weight: .bold))
    .tracking(compact ? -0.2 : -0.55)
    .lineLimit(1).minimumScaleFactor(0.76)
  }
  .accessibilityAddTraits(.isHeader)
 }
}

struct PanelSearchField: View {
 let title: String
 @Binding var text: String
 var focusOnOpen = false
 @FocusState private var focused: Bool
 var body: some View {
  HStack(spacing: 8) {
   Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
   TextField(BrowserUI.string(title), text: $text).textFieldStyle(.plain).focused($focused)
    .accessibilityLabel(BrowserUI.string(title))
   if !text.isEmpty {
    Button("Очистить поиск", systemImage: "xmark.circle.fill") { text = ""; focused = true }
     .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
   }
  }
  .padding(.horizontal, 12).frame(height: 35)
  .panelSurface(radius: 18)
  .overlay { if focused { Capsule().strokeBorder(.tint, lineWidth: 1.6).allowsHitTesting(false) } }
  .contentShape(.capsule)
  .simultaneousGesture(TapGesture().onEnded { focused = true })
  .onAppear { if focusOnOpen { focused = true } }
 }
}

extension NSWindow {
 /// Position on the owning browser's display before ordering the window front.
 @MainActor static func browserPanel(title: String, size: NSSize, on screen: NSScreen?) -> NSWindow {
  let bounds = screen?.visibleFrame
  let fitted = NSSize(width: min(size.width, (bounds?.width ?? size.width + 40) - 40),
                      height: min(size.height, (bounds?.height ?? size.height + 40) - 40))
  let panel = NSWindow(contentRect: NSRect(origin: .zero, size: fitted),
                       styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                       backing: .buffered, defer: false)
  panel.title = BrowserUI.string(title)
  panel.isReleasedWhenClosed = false
  panel.titleVisibility = .hidden
  panel.titlebarAppearsTransparent = true
  if let bounds {
   panel.setFrameOrigin(NSPoint(x: (bounds.midX - fitted.width / 2).rounded(),
                                y: (bounds.midY - fitted.height / 2).rounded()))
  } else { panel.center() }
  return panel
 }
}
