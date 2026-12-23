import SwiftUI
import CoreText

/// Use the actual outlines as the Liquid Glass surface, including the holes
/// in digits such as 0 and 8. Masking a glass rectangle loses its edge optics.
struct ClockShape: Shape {
 let glyphs: Path
 let width: CGFloat

 init?(time: String, font: NSFont, width: CGFloat) {
  let text = NSAttributedString(string: time, attributes: [.font: font, .kern: -font.pointSize * 0.026])
  let line = CTLineCreateWithAttributedString(text)
  guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return nil }
  var path = Path()
  for run in runs {
   for index in 0..<CTRunGetGlyphCount(run) {
    var glyph = CGGlyph()
    var origin = CGPoint.zero
    let range = CFRange(location: index, length: 1)
    CTRunGetGlyphs(run, range, &glyph)
    CTRunGetPositions(run, range, &origin)
    guard let outline = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
    path.addPath(Path(outline), transform: .init(translationX: origin.x, y: origin.y))
   }
  }
  guard !path.isEmpty else { return nil }
  self.glyphs = path
  self.width = width
 }

 func path(in rect: CGRect) -> Path {
  let bounds = glyphs.boundingRect
  let scale = min(1, rect.width / (bounds.width * width), rect.height / bounds.height)
  let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
   .scaledBy(x: width * scale, y: -scale)
   .translatedBy(x: -bounds.midX, y: -bounds.midY)
  return glyphs.applying(transform)
 }
}

struct ClockDigits: View {
 let date: Date
 let appearance: ClockAppearance
 let frost: Int
 let darkInk: Bool
 let size: CGFloat
 @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
 @Environment(\.colorSchemeContrast) private var contrast

 private var font: NSFont {
  let design: NSFontDescriptor.SystemDesign = switch appearance.font {
  case .system: .default
  case .rounded: .rounded
  case .serif: .serif
  case .monospaced: .monospaced
  }
  let weight: NSFont.Weight = switch appearance.weight {
  case .thin: .thin
  case .regular: .regular
  case .bold: .bold
  }
  let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
  return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
 }

 var body: some View {
  let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "ru_RU")))
  let ink = darkInk ? Color.black : Color.white
  let typeface = font
  Group {
   if let shape = ClockShape(time: time, font: typeface, width: CGFloat(appearance.width) / 100) {
    if reduceTransparency || contrast == .increased || appearance.glass == 0 {
     shape.fill(ink)
    } else {
     let strength = Double(appearance.glass) / 100
     // Thin strokes leave little wallpaper for the native material to blur.
     // Increase light scattering inside the glyph without fading its glass rim.
     let clarity = 0.79 - 0.41 * Double(frost) / 100
     Color.clear
      .startGlass(frost, in: shape)
      .environment(\.colorScheme, darkInk ? .dark : .light)
      .overlay {
       shape.fill(ink.opacity(1 - clarity * strength))
        .shadow(color: (darkInk ? Color.white : Color.black).opacity(0.55), radius: 5, y: 2)
       shape.stroke(LinearGradient(colors: [ink, ink.opacity(0.24), ink.opacity(0.9)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: max(0.65, size / 105) * strength)
        .shadow(color: (darkInk ? Color.white : Color.black).opacity(0.62), radius: 1.6, y: 1)
      }
    }
   } else {
    Text(time).font(Font(typeface)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.4)
   }
  }
  .frame(maxWidth: size * 5, minHeight: size * 1.24, maxHeight: size * 1.24)
  .contentShape(.rect)
  .accessibilityElement(children: .ignore).accessibilityLabel(time)
 }
}
