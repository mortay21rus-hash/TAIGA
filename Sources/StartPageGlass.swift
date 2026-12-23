import SwiftUI

/// The material under the clear lens scatters the wallpaper. The lens, text and
/// hit targets stay at full opacity across the entire range.
private struct StartGlass<S: Shape>: ViewModifier {
 let frost: Int
 let shape: S
 let interactive: Bool
 @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
 @Environment(\.colorSchemeContrast) private var contrast

 func body(content: Content) -> some View {
  if reduceTransparency || contrast == .increased {
   content.background(Color(nsColor: .windowBackgroundColor), in: shape)
  } else {
   content
    .glassEffect(.clear.interactive(interactive), in: shape)
    .background {
     shape.fill(.regularMaterial).opacity(Double(frost) / 100)
      .allowsHitTesting(false)
    }
  }
 }
}

extension View {
 /// Keep controls legible on both bright and dark photos, independently of
 /// the browser theme, without changing sheets, menus or clock optics.
 @MainActor func startGlass(_ model: BrowserModel, in shape: some Shape, interactive: Bool = false) -> some View {
  let light = model.startPageDarkInk
  return startGlass(model.preferences.startPageFrost, in: shape, interactive: interactive)
   .background((light ? Color.white : Color.black).opacity(light ? 0.22 : 0.3), in: shape)
   .environment(\.colorScheme, light ? .light : .dark)
 }

 func startGlass(_ frost: Int, in shape: some Shape, interactive: Bool = false) -> some View {
  modifier(StartGlass(frost: frost, shape: shape, interactive: interactive))
 }
}

struct StartFrostControl: View {
 let model: BrowserModel
 var showHeading = false
 @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
 @Environment(\.colorSchemeContrast) private var contrast

 var body: some View {
  if !reduceTransparency && contrast != .increased {
   if showHeading {
    Divider()
    Text("Новая вкладка").font(.headline)
   }
   FrostSlider(title: "Матовость стекла", value: Binding(
    get: { model.preferences.startPageFrost },
    set: { model.preferences.startPageFrost = $0; model.scheduleSave() }
   ))
   .accessibilityIdentifier("wallpaper.frost")
   .help("Стекло на новой вкладке для часов, даты, погоды, поиска, плиток и кнопок")
  }
 }
}

struct FrostSlider: View {
 let title: String
 @Binding var value: Int
 var body: some View {
  VStack(spacing: 4) {
   HStack {
    Text(BrowserUI.string(title))
    Spacer()
    Text("\(value)%").foregroundStyle(.secondary).monospacedDigit()
   }
   Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }), in: 0...100, step: 1)
    .accessibilityLabel(BrowserUI.string(title)).accessibilityValue("\(value)%")
   HStack {
    Text("Прозрачное")
    Spacer()
    Text("Матовое")
   }.font(.caption).foregroundStyle(.secondary)
  }
 }
}
