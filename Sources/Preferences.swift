import Foundation

struct Preferences: Codable, Equatable, Sendable {
 var sidebar = false; var theme = "system"; var wallpaper = ""; var shade = 0.16
 var showBookmarks = false
 var sleepMinutes = 15; var autoTranslate = true
 var restoreSession = true; var homePage = "https://ya.ru/"; var showHomeButton = false
 var searchEngine = "yandex"
 var localSuggestions = true
 enum CodingKeys: String, CodingKey { case sidebar, theme, wallpaper, shade, showBookmarks, sleepMinutes, autoTranslate, restoreSession, homePage, showHomeButton, searchEngine, localSuggestions }
 init() {}
 init(from decoder: Decoder) throws {
  let c = try decoder.container(keyedBy: CodingKeys.self)
  sidebar = try c.decodeIfPresent(Bool.self, forKey: .sidebar) ?? false
  theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "system"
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
 var sidebar: Bool?; var theme: String?; var wallpaper: String?; var shade: Double?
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
  let allowed: Set<String> = ["sidebar", "theme", "wallpaper", "shade", "showBookmarks", "sleepMinutes", "autoTranslate", "restoreSession", "homePage", "showHomeButton", "searchEngine", "localSuggestions"]
  guard Set(fields.keys).isSubset(of: allowed), !fields.values.contains(where: { $0 is NSNull }), JSONSerialization.isValidJSONObject(fields) else { throw PreferencesError(message: "Неизвестная или пустая настройка") }
  let patch: PreferencesPatch
  do { patch = try JSONDecoder().decode(PreferencesPatch.self, from: JSONSerialization.data(withJSONObject: fields)) }
  catch { throw PreferencesError(message: "Неверный тип значения настройки") }
  if let theme = patch.theme, !["system", "light", "dark"].contains(theme) { throw PreferencesError(message: "Тема: system, light или dark") }
  if let minutes = patch.sleepMinutes, ![0, 5, 15, 30].contains(minutes) { throw PreferencesError(message: "Время ожидания: 0, 5, 15 или 30 минут") }
  if let shade = patch.shade, !shade.isFinite || !(0...0.55).contains(shade) { throw PreferencesError(message: "Затемнение фона: от 0 до 0.55") }
  if let path = patch.wallpaper, !path.isEmpty && (!(path as NSString).isAbsolutePath || path.utf8.count > 4096 || path.contains("\0")) { throw PreferencesError(message: "Для фона нужен полный путь к локальному изображению") }
  if let engine = patch.searchEngine, !["yandex", "google", "duckduckgo"].contains(engine) { throw PreferencesError(message: "Неизвестная поисковая система") }
  if let home = patch.homePage, home.utf8.count > 4096 || home.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { throw PreferencesError(message: "Некорректный адрес домашней страницы") }
  var result = self
  if let value = patch.sidebar { result.sidebar = value }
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
