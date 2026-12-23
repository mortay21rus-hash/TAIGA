import SwiftUI
import ImageIO

extension StartWallpaper {
 var title: String { BrowserUI.string(sourceTitle) }
 private var sourceTitle: String {
  switch self {
  case .automatic: "По времени суток"
  case .dawn: "Рассвет"
  case .day: "День"
  case .evening: "Вечер"
  case .night: "Ночь"
  case .lagoon: "Лагуна"
  case .silk: "Шёлк"
  case .orbit: "Орбита"
  case .dunes: "Дюны"
  }
 }
}

extension WallpaperSeason {
 var title: String { BrowserUI.string(sourceTitle) }
 private var sourceTitle: String {
  switch self {
  case .automatic: "По календарю"
  case .spring: "Весна"
  case .summer: "Лето"
  case .autumn: "Осень"
  case .winter: "Зима"
  }
 }
}

struct StartWallpaperPicker: View {
 @Bindable var model: BrowserModel
 private var selected: StartWallpaper? {
  model.preferences.wallpaper.isEmpty ? model.preferences.wallpaperPreset : nil
 }
 private func choose(_ preset: StartWallpaper) {
  model.preferences.wallpaper = ""
  model.preferences.wallpaperPreset = preset
 }
 private var season: Binding<WallpaperSeason> {
  Binding(get: { model.preferences.wallpaperSeason }, set: {
   model.preferences.wallpaperSeason = $0
   if selected.map(StartWallpaper.abstract.contains) ?? true { choose(.automatic) }
  })
 }

 var body: some View {
  HStack {
   Text("Обои")
   Spacer()
   Button("Выбрать фото…", systemImage: "photo") { model.chooseWallpaper() }
  }
  Picker("Сезон", selection: season) {
   ForEach(WallpaperSeason.allCases, id: \.self) { Text($0.title).tag($0) }
  }.pickerStyle(.segmented)
  Toggle("По времени суток", isOn: Binding(
   get: { selected == .automatic },
   set: { choose($0 ? .automatic : StartWallpaper.automatic.resolved(at: .now)) }
  ))
  .accessibilityIdentifier("wallpaper.automatic")
  .help("Рассвет с 5:00, день с 9:00, вечер с 18:00, ночь с 22:00 по времени Mac")
  TimelineView(.everyMinute) { context in
   VStack(spacing: 12) {
    row(StartWallpaper.landscape, date: context.date)
    row(StartWallpaper.abstract, date: context.date)
   }
  }
 }

 private func row(_ presets: [StartWallpaper], date: Date) -> some View {
  HStack(spacing: 10) {
   ForEach(presets, id: \.self) { preset in
    let active = selected?.resolved(at: date) == preset
    Button { choose(preset) } label: {
     VStack(spacing: 5) {
      WallpaperThumbnail(name: preset.resource(season: season.wrappedValue, date: date))
       .overlay {
        if active {
         RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.9), lineWidth: 2)
          .padding(-1).overlay { RoundedRectangle(cornerRadius: 11).stroke(.tint, lineWidth: 2).padding(-2) }
        }
       }
       .overlay(alignment: .bottomTrailing) {
        if active {
         Image(systemName: selected == .automatic ? "clock.fill" : "checkmark.circle.fill")
          .font(.system(size: 16)).symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
          .shadow(radius: 3).padding(5)
        }
       }
      Text(preset.title).font(.caption).lineLimit(1)
     }.contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(preset.title)
    .accessibilityIdentifier("wallpaper." + preset.rawValue)
    .accessibilityAddTraits(active ? .isSelected : [])
   }
  }
 }
}

private struct WallpaperThumbnail: View {
 let name: String
 @State private var image: CGImage?
 var body: some View {
  RoundedRectangle(cornerRadius: 9)
   .fill(.quaternary)
   .aspectRatio(1.6, contentMode: .fit)
   .overlay {
    if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
   }
   .clipShape(.rect(cornerRadius: 9))
   .task(id: name) {
    let sourceName = name
    let thumbnail = await Task.detached(priority: .utility) {
     WallpaperImage.thumbnail(named: sourceName)
    }.value
    if !Task.isCancelled { image = thumbnail }
   }
 }
}
