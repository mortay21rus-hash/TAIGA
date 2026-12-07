import SwiftUI

struct StartClockView: View {
 let darkInk: Bool
 let openWeather: () -> Void
 @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
 @Environment(\.colorSchemeContrast) private var contrast
 @State private var weather: StartWeatherSnapshot?
 private let russian = Locale(identifier: "ru_RU")
 var body: some View {
  TimelineView(.everyMinute) { context in
   VStack(spacing: 8) {
    clock(context.date)
    HStack(spacing: 14) {
     Text(context.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(russian))
     Button(action: openWeather) {
      if let weather, weather.isFresh(at: .now) {
       HStack(spacing: 6) { Image(systemName: weather.symbol).accessibilityHidden(true); Text(weather.temperatureText).monospacedDigit() }
        .accessibilityLabel("Яндекс Погода: \(weather.region), \(weather.temperatureText), \(weather.condition)")
      } else { Label("Погода", systemImage: "cloud").accessibilityLabel("Открыть Яндекс Погоду") }
     }.buttonStyle(.plain).help(weatherHelp(at: .now))
    }.font(.system(size: 17, weight: .medium)).foregroundStyle(.primary)
     .padding(.horizontal, 18).padding(.vertical, 10)
     .glassEffect(.regular, in: .capsule)
   }
  }
  .task {
   while !Task.isCancelled {
    var delay: Duration = .seconds(1800)
    do { weather = try await StartWeatherClient.shared.current() }
    catch { if Task.isCancelled { return }; delay = .seconds(300) }
    do { try await Task.sleep(for: delay) } catch { return }
   }
  }
 }
 private func weatherHelp(at date: Date) -> String {
  guard let weather, weather.isFresh(at: date) else { return "Яндекс Погода · автоматическое определение региона. Нажми, чтобы открыть прогноз." }
  return "\(weather.region) · \(weather.condition)\nЯндекс Погода · регион определён автоматически"
 }
 private func clock(_ date: Date) -> some View {
  let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(russian))
  let glyphs = Text(time).font(.system(size: 116, weight: .thin)).monospacedDigit().tracking(-3).lineLimit(1).minimumScaleFactor(0.65)
  return glyphs.hidden().overlay {
   if reduceTransparency || contrast == .increased { glyphs.foregroundStyle(darkInk ? Color.black : Color.white) }
   else {
    Rectangle().fill(.clear)
     .glassEffect(.regular.tint(.white.opacity(0.08)), in: .rect(cornerRadius: 8))
     .mask(glyphs)
     .overlay { glyphs.foregroundStyle(LinearGradient(colors: darkInk ? [.black.opacity(0.88), .black.opacity(0.56), .black.opacity(0.82)] : [.white.opacity(0.9), .white.opacity(0.22), .white.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)) }
   }
  }.shadow(color: .black.opacity(darkInk ? 0.06 : 0.2), radius: 8, y: 3)
   .accessibilityElement(children: .ignore).accessibilityLabel(time)
 }
}
