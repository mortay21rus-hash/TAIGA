import SwiftUI

extension BrowserTheme {
 var isColored: Bool {
  if case .color = self { return true }
  return false
 }

 var title: String {
  switch self {
  case .system: return BrowserUI.string("Как в системе")
  case .light: return BrowserUI.string("Светлая")
  case .dark: return BrowserUI.string("Тёмная")
  case let .color(style, hue):
   let name = switch hue {
   case .blue: "Синий"
   case .turquoise: "Бирюзовый"
   case .green: "Зелёный"
   case .yellow: "Жёлтый"
   case .orange: "Оранжевый"
   case .coral: "Коралловый"
   case .purple: "Фиолетовый"
   }
   let variant = switch style {
   case .pastel: "Пастель"
   case .bright: "Яркие вкладки"
   case .solid: "Цветные панели"
   case .contrast: "Контраст"
   }
   return BrowserUI.string(name) + " · " + BrowserUI.string(variant)
  }
 }
}

private struct SampleTab: Shape {
 func path(in rect: CGRect) -> Path {
  let x = rect.width * 0.5, y = rect.height * 0.48, r = rect.width * 0.1
  var path = Path()
  path.move(to: CGPoint(x: 0, y: r))
  path.addLine(to: CGPoint(x: x - r, y: r))
  path.addQuadCurve(to: CGPoint(x: x, y: 2 * r), control: CGPoint(x: x, y: r))
  path.addLine(to: CGPoint(x: x, y: y - r))
  path.addQuadCurve(to: CGPoint(x: x + r, y: y), control: CGPoint(x: x, y: y))
  path.addLine(to: CGPoint(x: rect.maxX, y: y))
  path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
  path.addLine(to: CGPoint(x: 0, y: rect.maxY))
  path.closeSubpath()
  return path
 }
}

struct ThemeSample: View {
 let theme: BrowserTheme
 let size: CGFloat
 @Environment(\.colorScheme) private var scheme
 @Environment(\.colorSchemeContrast) private var contrast

 var body: some View {
  let palette = BrowserPalette(theme, systemDark: scheme == .dark)
  let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
  ZStack(alignment: .topLeading) {
   Rectangle().fill(palette.stripFill)
   SampleTab().fill(palette.bar.color)
   Image(systemName: "plus").font(.system(size: size * 0.15, weight: .medium))
    .foregroundStyle(palette.symbols(contrast))
    .frame(width: size * 0.27, height: size * 0.27)
    .background(palette.bar.color, in: .circle)
    .position(x: size * 0.74, y: size * 0.27)
   Image(systemName: "arrow.clockwise").font(.system(size: size * 0.21))
    .foregroundStyle(palette.symbols(contrast))
    .position(x: size * 0.26, y: size * 0.73)
   RoundedRectangle(cornerRadius: size * 0.1).fill(palette.field.color)
    .overlay { RoundedRectangle(cornerRadius: size * 0.1).strokeBorder(palette.field.ink.opacity(0.06)) }
    .frame(width: size * 0.64, height: size * 0.37)
    .offset(x: size * 0.50, y: size * 0.55)
  }
  .frame(width: size, height: size).clipShape(shape)
  .overlay { shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.8) }
  .accessibilityHidden(true)
 }
}

private struct ThemeChoice: View {
 let theme: BrowserTheme
 let selected: Bool
 let choose: () -> Void
 @State private var hovered = false

 var body: some View {
  Button(action: choose) {
   ThemeSample(theme: theme, size: 64)
    .padding(4)
    .overlay {
     RoundedRectangle(cornerRadius: 21, style: .continuous)
      .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(hovered ? 0.25 : 0), lineWidth: 2)
    }
    .overlay(alignment: .bottomTrailing) {
     if selected {
      Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
       .frame(width: 19, height: 19).background(Color.accentColor, in: .circle)
       .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
     }
    }
    .contentShape(.rect)
  }
  .buttonStyle(.plain)
  .onHover { hovered = $0 }
  .help(theme.title).accessibilityLabel(theme.title)
  .accessibilityAddTraits(selected ? .isSelected : [])
  .accessibilityIdentifier("settings.theme." + theme.rawValue)
 }
}

struct BrowserThemePicker: View {
 let model: BrowserModel
 let save: (BrowserTheme) -> Void
 @Environment(\.dismiss) private var dismiss

 var body: some View {
  let current = model.previewTheme ?? model.preferences.theme
  VStack(alignment: .leading, spacing: 20) {
   HStack {
    Text("Цветовая схема").font(.system(size: 23, weight: .bold)).accessibilityAddTraits(.isHeader)
    Spacer()
    Button { dismiss() } label: {
     Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26)
    }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("Закрыть")
     .accessibilityIdentifier("settings.theme.close")
   }
   Grid(horizontalSpacing: 16, verticalSpacing: 12) {
    ForEach(BrowserTheme.Style.allCases, id: \.self) { style in
     GridRow {
      ForEach(BrowserTheme.Hue.allCases, id: \.self) { hue in
       let theme = BrowserTheme.color(style, hue)
       ThemeChoice(theme: theme, selected: current == theme) {
        preview(theme)
       }
      }
     }
    }
   }
   HStack(spacing: 10) {
    Text(current.title).font(.body.weight(.medium)).lineLimit(1)
    Spacer()
    Button("Отмена") { dismiss() }
     .buttonStyle(.glass).keyboardShortcut(.cancelAction)
     .accessibilityIdentifier("settings.theme.cancel")
    Button("Сохранить") {
     save(current)
     dismiss()
    }
    .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
    .disabled(current == model.preferences.theme)
    .accessibilityIdentifier("settings.theme.save")
   }.controlSize(.large)
  }
  .padding(.horizontal, 28).padding(.vertical, 22)
  .frame(width: 656)
  .panelBackground()
  .onDisappear { preview(nil) }
 }

 private func preview(_ theme: BrowserTheme?) {
  // Drafts affect chrome only. They never enter a session save or restyle a document.
  model.previewTheme = theme
  model.coordinator?.updateChromePalette()
 }
}
