import SwiftUI

struct StartClockView: View {
 let model: BrowserModel
 let darkInk: Bool
 let openWeather: () -> Void
 @AppStorage("TAIGA.fetchStartWeather", store: AppConfiguration.defaults) private var fetchWeather = false
 @State private var editingClock = false
 @State private var weather: StartWeatherSnapshot?
 var body: some View {
  TimelineView(.everyMinute) { context in
   VStack(spacing: 8) {
    Button { editingClock.toggle() } label: {
     ClockDigits(date: context.date, appearance: model.preferences.clock, frost: model.preferences.clockFrost, darkInk: darkInk, size: 116)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("start.clock")
    .accessibilityHint("Настроить часы")
    .help("Настроить часы")
    .springPopover(isPresented: $editingClock, arrowEdge: .bottom) {
     VStack(alignment: .leading, spacing: 14) {
      PanelHeading(title: "Часы", symbol: "clock.fill", color: .indigo, compact: true)
      ClockControls(model: model)
      StartFrostControl(model: model, showHeading: true)
     }.padding(18).frame(width: 350).panelBackground()
    }
    HStack(spacing: 14) {
     Text(context.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(BrowserUI.locale))
     Button(action: openWeather) {
      if let weather, weather.isFresh(at: .now) {
       HStack(spacing: 6) { Image(systemName: weather.symbol).accessibilityHidden(true); Text(weather.temperatureText).monospacedDigit() }
        .accessibilityLabel("Яндекс Погода: \(weather.region), \(weather.temperatureText), \(weather.condition)")
      } else { Label("Погода", systemImage: "cloud").accessibilityLabel("Открыть Яндекс Погоду") }
     }.buttonStyle(.plain).help(weatherHelp(at: .now))
    }.font(.system(size: 17, weight: .medium)).foregroundStyle(.primary)
     .padding(.horizontal, 18).padding(.vertical, 10)
     .startGlass(model, in: .capsule)
   }
  }
  .task(id: fetchWeather) {
   guard fetchWeather, !AppConfiguration.isPrivate else { weather = nil; return }
   while !Task.isCancelled {
    var delay: Duration = .seconds(1800)
    do {
     let value = try await StartWeatherClient.shared.current()
     guard !Task.isCancelled else { return }
     weather = value
    }
    catch { if Task.isCancelled { return }; delay = .seconds(300) }
    do { try await Task.sleep(for: delay) } catch { return }
   }
  }
 }
 private func weatherHelp(at date: Date) -> String {
  guard let weather, weather.isFresh(at: date) else { return "Яндекс Погода · автоматическое определение региона. Нажми, чтобы открыть прогноз." }
  return "\(weather.region) · \(weather.condition)\nЯндекс Погода · регион определён автоматически"
 }
}

struct ClockPreview: View {
 let model: BrowserModel
 var body: some View {
  TimelineView(.everyMinute) { context in
   ClockDigits(date: context.date, appearance: model.preferences.clock, frost: model.preferences.clockFrost, darkInk: model.startPageDarkInk, size: 66)
    .frame(maxWidth: .infinity).frame(height: 110)
    .background {
     if let wallpaper = model.startPageWallpaper {
      Image(decorative: wallpaper, scale: 1)
       .resizable().scaledToFill().overlay(.black.opacity(model.preferences.shade))
     }
    }
    .clipShape(.rect(cornerRadius: 12))
  }.accessibilityHidden(true)
 }
}

struct ClockControls: View {
 let model: BrowserModel
 @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
 @Environment(\.colorSchemeContrast) private var contrast
 private var style: Binding<ClockAppearance> {
  Binding(get: { model.preferences.clock }, set: {
   model.preferences.clock = $0
   model.scheduleSave()
  })
 }

 var body: some View {
  Picker("Шрифт", selection: style.font) {
   Text("Системный").tag(ClockAppearance.Typeface.system)
   Text("Скруглённый").tag(ClockAppearance.Typeface.rounded)
   Text("С засечками").tag(ClockAppearance.Typeface.serif)
   Text("Моноширинный").tag(ClockAppearance.Typeface.monospaced)
  }
  Picker("Начертание", selection: style.weight) {
   Text("Тонкое").tag(ClockAppearance.Weight.thin)
   Text("Обычное").tag(ClockAppearance.Weight.regular)
   Text("Жирное").tag(ClockAppearance.Weight.bold)
  }
  percent("Ширина", style.width, ClockAppearance.widthRange)
  if reduceTransparency || contrast == .increased {
   Text("Настройки универсального доступа macOS оставляют цифры непрозрачными.")
    .font(.caption).foregroundStyle(.secondary)
  } else {
   percent("Стекло цифр", style.glass, ClockAppearance.glassRange)
   if model.preferences.clock.glass > 0 {
    Toggle("Матовость как на всей вкладке", isOn: Binding(
     get: { model.preferences.clockUsesPageFrost },
     set: { follow in
      if !follow { model.preferences.clock.transparency = 100 - model.preferences.startPageFrost }
      model.preferences.clockUsesPageFrost = follow
      model.scheduleSave()
     }
    )).help("Использовать общую матовость стекла для часов")
    if !model.preferences.clockUsesPageFrost {
     FrostSlider(title: "Матовость часов", value: Binding(
      get: { 100 - style.transparency.wrappedValue },
      set: { style.transparency.wrappedValue = 100 - $0 }
     ))
    }
   }
  }
  Button("Сбросить настройки часов") {
   model.preferences.clockUsesPageFrost = true
   style.wrappedValue = ClockAppearance()
  }
  .disabled(model.preferences.clock == ClockAppearance() && model.preferences.clockUsesPageFrost)
 }

 private func percent(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
  let number = Binding<Double>(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) })
  return HStack {
   Text(BrowserUI.string(title)).frame(minWidth: 100, alignment: .leading)
   Slider(value: number, in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
    .accessibilityLabel(BrowserUI.string(title)).accessibilityValue("\(value.wrappedValue)%")
   Text("\(value.wrappedValue)%").monospacedDigit().frame(width: 48, alignment: .trailing)
    .foregroundStyle(.secondary)
  }
 }
}
