import Foundation

enum WallpaperSeason: String, CaseIterable, Codable, Sendable {
 case automatic, spring, summer, autumn, winter

 func resolved(at date: Date, calendar: Calendar = .autoupdatingCurrent) -> Self {
  guard self == .automatic else { return self }
  switch calendar.component(.month, from: date) {
  case 3...5: return .spring
  case 6...8: return .summer
  case 9...11: return .autumn
  default: return .winter
  }
 }
}

enum StartWallpaper: String, CaseIterable, Codable, Sendable {
 case automatic, dawn, day, evening, night, lagoon, silk, orbit, dunes

 static let landscape: [Self] = [.dawn, .day, .evening, .night]
 static let abstract: [Self] = [.lagoon, .silk, .orbit, .dunes]

 func resource(season: WallpaperSeason, date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
  if Self.abstract.contains(self) { return rawValue }
  let prefix = season.resolved(at: date, calendar: calendar).rawValue
  return prefix + "-" + resolved(at: date, calendar: calendar).rawValue
 }

 func nextChange(after date: Date, season: WallpaperSeason, calendar: Calendar = .autoupdatingCurrent) -> Date? {
  guard !Self.abstract.contains(self) else { return nil }
  var candidates: [Date] = []
  if self == .automatic {
   for hour in [5, 9, 18, 22] {
    if let next = calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: 0), matchingPolicy: .nextTime) {
     candidates.append(next)
    }
   }
  }
  if season == .automatic, let month = calendar.dateInterval(of: .month, for: date) {
   candidates.append(month.end)
  }
  return candidates.min()
 }

 func resolved(at date: Date, calendar: Calendar = .autoupdatingCurrent) -> Self {
  guard self == .automatic else { return self }
  switch calendar.component(.hour, from: date) {
  case 5..<9: return .dawn
  case 9..<18: return .day
  case 18..<22: return .evening
  default: return .night
  }
 }
}

struct ClockAppearance: Codable, Equatable, Sendable {
 enum Typeface: String, Codable, Sendable { case system, rounded, serif, monospaced }
 enum Weight: String, Codable, Sendable { case thin, regular, bold }
 static let widthRange = 80...150
 static let transparencyRange = 0...100
 static let glassRange = 0...100
 var font: Typeface = .system
 var weight: Weight = .thin
 var width = 100
 var transparency = 0
 var glass = 50

 var isValid: Bool {
  Self.widthRange.contains(width) && Self.transparencyRange.contains(transparency) && Self.glassRange.contains(glass)
 }
}

/// Keep a single string on disk and over MCP, including the three original values.
enum BrowserTheme: RawRepresentable, Codable, Hashable, Sendable {
 enum Style: String, CaseIterable, Sendable { case pastel, bright, solid, contrast }
 enum Hue: String, CaseIterable, Sendable { case blue, turquoise, green, yellow, orange, coral, purple }
 case system, light, dark
 case color(Style, Hue)

 init?(rawValue: String) {
  switch rawValue {
  case "system": self = .system
  case "light": self = .light
  case "dark": self = .dark
  default:
   guard let separator = rawValue.firstIndex(of: "-"),
         let style = Style(rawValue: String(rawValue[..<separator])),
         let hue = Hue(rawValue: String(rawValue[rawValue.index(after: separator)...])) else { return nil }
   self = .color(style, hue)
  }
 }

 var rawValue: String {
  switch self {
  case .system: "system"
  case .light: "light"
  case .dark: "dark"
  case let .color(style, hue): style.rawValue + "-" + hue.rawValue
  }
 }

 /// Native dialogs and internal pages only accept a light or dark appearance.
 var darkAppearance: Bool? {
  switch self {
  case .system: nil
  case .dark, .color(.contrast, _): true
  default: false
  }
 }
}

struct Preferences: Codable, Equatable, Sendable {
 var sidebar = false; var theme: BrowserTheme = .system; var wallpaper = ""; var shade = 0.16
 var tabWrapMode: TabWrapMode = .expand
 var blurPanels = false
 var wallpaperPreset: StartWallpaper = .automatic
 var wallpaperSeason: WallpaperSeason = .automatic
 var startPageFrost = 35
 var clockUsesPageFrost = true
 var clock = ClockAppearance()

 var clockFrost: Int {
  clockUsesPageFrost ? startPageFrost : 100 - clock.transparency
 }

 var showBookmarks = false
 var sleepMinutes = 15; var autoTranslate = true
 var restoreSession = true; var homePage = "https://ya.ru/"; var showHomeButton = false
 var searchEngine = "yandex"
 var localSuggestions = true
 enum CodingKeys: String, CodingKey { case sidebar, tabWrapMode, blurPanels, clock, clockUsesPageFrost, startPageFrost, theme, wallpaper, wallpaperPreset, wallpaperSeason, shade, showBookmarks, sleepMinutes, autoTranslate, restoreSession, homePage, showHomeButton, searchEngine, localSuggestions }
 init() {}
 init(from decoder: Decoder) throws {
  let c = try decoder.container(keyedBy: CodingKeys.self)
  sidebar = try c.decodeIfPresent(Bool.self, forKey: .sidebar) ?? false
  if let rawMode = try c.decodeIfPresent(String.self, forKey: .tabWrapMode) {
   tabWrapMode = TabWrapMode(rawValue: rawMode) ?? .expand
  }
  blurPanels = try c.decodeIfPresent(Bool.self, forKey: .blurPanels) ?? false
  if let saved = try? c.decode(ClockAppearance.self, forKey: .clock), saved.isValid { clock = saved }
  if let preset = try? c.decode(StartWallpaper.self, forKey: .wallpaperPreset) { wallpaperPreset = preset }
  if let season = try? c.decode(WallpaperSeason.self, forKey: .wallpaperSeason) { wallpaperSeason = season }
  if let frost = try? c.decode(Int.self, forKey: .startPageFrost), (0...100).contains(frost) { startPageFrost = frost }
  clockUsesPageFrost = (try? c.decode(Bool.self, forKey: .clockUsesPageFrost)) ?? true
  theme = (try? c.decode(BrowserTheme.self, forKey: .theme)) ?? .system
  wallpaper = try c.decodeIfPresent(String.self, forKey: .wallpaper) ?? ""
  shade = try c.decodeIfPresent(Double.self, forKey: .shade) ?? 0.16
  showBookmarks = try c.decodeIfPresent(Bool.self, forKey: .showBookmarks) ?? false
  sleepMinutes = try c.decodeIfPresent(Int.self, forKey: .sleepMinutes) ?? 15
  autoTranslate = try c.decodeIfPresent(Bool.self, forKey: .autoTranslate) ?? true
  restoreSession = try c.decodeIfPresent(Bool.self, forKey: .restoreSession) ?? true
  homePage = try c.decodeIfPresent(String.self, forKey: .homePage) ?? "https://ya.ru/"
  showHomeButton = try c.decodeIfPresent(Bool.self, forKey: .showHomeButton) ?? false
  searchEngine = try c.decodeIfPresent(String.self, forKey: .searchEngine) ?? "yandex"
  localSuggestions = try c.decodeIfPresent(Bool.self, forKey: .localSuggestions) ?? true
 }
}
private struct PreferencesPatch: Decodable {
 struct ClockPatch: Decodable {
  var font: ClockAppearance.Typeface?
  var weight: ClockAppearance.Weight?
  var width, transparency, glass: Int?
 }
 var clock: ClockPatch?
 var clockUsesPageFrost: Bool?
 var startPageFrost: Int?
 var wallpaperPreset: StartWallpaper?
 var wallpaperSeason: WallpaperSeason?
 var tabWrapMode: TabWrapMode?
 var blurPanels: Bool?
 var sidebar: Bool?; var theme: BrowserTheme?; var wallpaper: String?; var shade: Double?
 var showBookmarks: Bool?; var sleepMinutes: Int?; var autoTranslate: Bool?
 var restoreSession: Bool?; var homePage: String?; var showHomeButton: Bool?; var searchEngine: String?
 var localSuggestions: Bool?
}
struct PreferencesError: LocalizedError {
 let message: String
 var errorDescription: String? { message }
}
extension Preferences {
 func applying(_ fields: [String: Any]) throws -> Preferences {
  let allowed: Set<String> = ["sidebar", "tabWrapMode", "blurPanels", "clock", "clockUsesPageFrost", "startPageFrost", "wallpaperPreset", "wallpaperSeason", "theme", "wallpaper", "shade", "showBookmarks", "sleepMinutes", "autoTranslate", "restoreSession", "homePage", "showHomeButton", "searchEngine", "localSuggestions"]
  guard Set(fields.keys).isSubset(of: allowed), !fields.values.contains(where: { $0 is NSNull }), JSONSerialization.isValidJSONObject(fields) else { throw PreferencesError(message: "Неизвестная или пустая настройка") }
  let patch: PreferencesPatch
  do { patch = try JSONDecoder().decode(PreferencesPatch.self, from: JSONSerialization.data(withJSONObject: fields)) }
  catch { throw PreferencesError(message: "Неверный тип значения настройки") }
  if let minutes = patch.sleepMinutes, ![0, 5, 15, 30].contains(minutes) { throw PreferencesError(message: "Время ожидания: 0, 5, 15 или 30 минут") }
  if let shade = patch.shade, !shade.isFinite || !(0...0.55).contains(shade) { throw PreferencesError(message: "Затемнение фона: от 0 до 0.55") }
  if let path = patch.wallpaper, !path.isEmpty && (!(path as NSString).isAbsolutePath || path.utf8.count > 4096 || path.contains("\0")) { throw PreferencesError(message: "Для фона нужен полный путь к локальному изображению") }
  if let engine = patch.searchEngine, !["yandex", "google", "duckduckgo"].contains(engine) { throw PreferencesError(message: "Неизвестная поисковая система") }
  if let home = patch.homePage, home.utf8.count > 4096 || home.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { throw PreferencesError(message: "Некорректный адрес домашней страницы") }
  var result = self
  if let change = patch.clock, let values = fields["clock"] as? [String: Any] {
   guard Set(values.keys).isSubset(of: ["font", "weight", "width", "transparency", "glass"]),
         !values.values.contains(where: { $0 is NSNull }) else { throw PreferencesError(message: "Неизвестный или пустой параметр часов") }
   if let font = change.font { result.clock.font = font }
   if let weight = change.weight { result.clock.weight = weight }
   if let width = change.width { result.clock.width = width }
   if let transparency = change.transparency { result.clock.transparency = transparency }
   if let glass = change.glass { result.clock.glass = glass }
   guard result.clock.isValid else { throw PreferencesError(message: "Значение настройки часов вне допустимого диапазона") }
  }
  if let value = patch.startPageFrost {
   guard (0...100).contains(value) else { throw PreferencesError(message: "Матовость стекла должна быть от 0 до 100%") }
   result.startPageFrost = value
  }
  if let value = patch.clockUsesPageFrost { result.clockUsesPageFrost = value }
  if let season = patch.wallpaperSeason { result.wallpaperSeason = season }
  if let preset = patch.wallpaperPreset {
   guard patch.wallpaper?.isEmpty != false else { throw PreferencesError(message: "Выбери встроенный фон или файл") }
   result.wallpaperPreset = preset
   result.wallpaper = ""
  }
  if let value = patch.sidebar { result.sidebar = value }
  if let value = patch.tabWrapMode { result.tabWrapMode = value }
  if let value = patch.blurPanels { result.blurPanels = value }
  if let value = patch.theme { result.theme = value }
  if let value = patch.wallpaper { result.wallpaper = value }
  if let value = patch.shade { result.shade = value }
  if let value = patch.showBookmarks { result.showBookmarks = value }
  if let value = patch.sleepMinutes { result.sleepMinutes = value }
  if let value = patch.autoTranslate { result.autoTranslate = value }
  if let value = patch.restoreSession { result.restoreSession = value }
  if let value = patch.homePage { result.homePage = value }
  if let value = patch.showHomeButton { result.showHomeButton = value }
  if let value = patch.searchEngine { result.searchEngine = value }
  if let value = patch.localSuggestions { result.localSuggestions = value }
  return result
 }
}
