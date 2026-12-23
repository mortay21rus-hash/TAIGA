import SwiftUI

// Only chrome glyphs read this value. SwiftUI also forwards a parent foreground
// style to its popovers, where the material can have the opposite brightness.
private enum BrowserSymbolColor: EnvironmentKey {
 static let defaultValue = Color.primary
}

extension EnvironmentValues {
 var browserSymbolColor: Color {
  get { self[BrowserSymbolColor.self] }
  set { self[BrowserSymbolColor.self] = newValue }
 }
}

/// The strip, selected tab and address field are independent surfaces.
/// Use the same values for real windows and the miniature theme previews.
struct BrowserPalette {
 struct Surface {
  let color: Color
  let ink: Color
  let dark: Bool

  init(_ rgb: UInt32) {
   func component(_ shift: Int) -> Double { Double((rgb >> shift) & 255) / 255 }
   let r = component(16), g = component(8), b = component(0)
   color = Color(.sRGB, red: r, green: g, blue: b)
   func linear(_ value: Double) -> Double {
    value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
   }
   let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
   dark = luminance < 0.179
   ink = dark ? .white : .black
  }
 }

 private struct Pigment {
  let pastel, bright, solid, deep, field: UInt32
  init(_ hue: BrowserTheme.Hue) {
   (pastel, bright, solid, deep, field) = switch hue {
   case .blue:      (0xD1E5FB, 0x4893EB, 0x4893EB, 0x2E71C1, 0x4185D6)
   case .turquoise: (0xCAECF5, 0x84CFE1, 0x57B9D1, 0x0583A2, 0x4FA8BF)
   case .green:     (0xDAEDB3, 0x8CBE2B, 0x7EAE1F, 0x638523, 0x729E1C)
   case .yellow:    (0xF8E9AF, 0xFFCC02, 0xFFCC02, 0xF1A522, 0xF3C301)
   case .orange:    (0xFFE1CC, 0xF38A12, 0xF38A12, 0xCF6317, 0xDD7E0D)
   case .coral:     (0xFAD1D1, 0xF46767, 0xF46767, 0xBD4544, 0xDE5D5C)
   case .purple:    (0xF2D7FC, 0xC27DDB, 0xC27DDB, 0x874B9E, 0xB071C8)
   }
  }
 }

 let strip, bar, field: Surface
 let colored, fieldIsColored: Bool
 private let lightSymbols: Bool
 let stripFill: LinearGradient
 let selectedFill: LinearGradient

 init(_ theme: BrowserTheme, systemDark: Bool) {
  let dark = theme.darkAppearance ?? systemDark
  if case let .color(style, hue) = theme {
   let pigment = Pigment(hue)
   colored = true
   fieldIsColored = style == .solid || style == .contrast
   lightSymbols = fieldIsColored && hue != .yellow
   switch style {
   case .pastel, .bright:
    strip = Surface(style == .pastel ? pigment.pastel : pigment.bright)
    bar = Surface(0xFFFFFF)
    field = Surface(0xF4F4F4)
   case .solid, .contrast:
    strip = Surface(style == .solid ? pigment.deep : 0x2B2B2B)
    bar = Surface(pigment.solid)
    field = Surface(pigment.field)
   }
  } else {
   colored = false
   fieldIsColored = false
   lightSymbols = dark
   strip = Surface(dark ? 0x242630 : 0xCECCCE)
   bar = Surface(dark ? 0x46464F : 0xFFFFFF)
   field = Surface(dark ? 0x32333D : 0xF2F2F2)
  }

  let neutralLight = !colored && !dark
  stripFill = LinearGradient(colors: neutralLight
   ? [strip.color, Surface(0xDBD9DB).color, Surface(0xC6C5C9).color, Surface(0xD6D4D5).color, strip.color]
   : [strip.color, strip.color], startPoint: .leading, endPoint: .trailing)
  selectedFill = LinearGradient(colors: [!colored && dark ? Surface(0x505058).color : bar.color, bar.color],
                                startPoint: .top, endPoint: .center)
 }

 func symbols(_ contrast: ColorSchemeContrast) -> Color {
  contrast == .increased ? bar.ink : lightSymbols ? .white : .black
 }

 func stripOpacity(blur: Bool) -> Double { blur ? (colored ? 0.88 : 0.48) : 1 }
 var tintOpacity: Double { fieldIsColored ? 0.90 : bar.dark ? 0.78 : 0.68 }
}

/// Leave rounded shoulders at the top corners of the navigation bar.
struct TabShelf: Shape {
 let navigationHeight: CGFloat
 func path(in rect: CGRect) -> Path {
  var path = Path(rect)
  let bar = CGRect(x: rect.minX, y: rect.maxY - navigationHeight, width: rect.width, height: navigationHeight)
  path.addPath(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8).path(in: bar))
  return path
 }
}
