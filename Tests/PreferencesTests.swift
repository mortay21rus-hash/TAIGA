import Foundation
@main struct PreferencesTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let original = Preferences()
  let patch: [String: Any] = ["sidebar": true, "tabWrapMode": "compact", "blurPanels": true, "theme": "dark", "showBookmarks": true, "autoTranslate": false, "sleepMinutes": 30, "shade": 0.4, "wallpaper": "/tmp/TAIGA test.png"]
  let updated = try original.applying(patch)
  check(updated.sidebar && updated.tabWrapMode == .compact && updated.blurPanels && updated.theme == .dark && updated.showBookmarks && !updated.autoTranslate && updated.sleepMinutes == 30 && updated.shade == 0.4 && updated.wallpaper == "/tmp/TAIGA test.png", "all native settings can be updated together")
  check(try updated.applying([:]) == updated, "reading settings preserves all values")
  check(original == Preferences(), "applying a patch leaves the previous value unchanged")
  let themes = BrowserTheme.Style.allCases.flatMap { style in BrowserTheme.Hue.allCases.map { BrowserTheme.color(style, $0) } }
  check(Set(themes.map(\.rawValue)).count == 28, "four styles use seven distinct colors each")
  for theme in themes + [.system, .light, .dark] {
   let selected = try updated.applying(["theme": theme.rawValue])
   var expected = updated
   expected.theme = theme
   let data = try JSONEncoder().encode(selected)
   let wire = try JSONSerialization.jsonObject(with: data) as? [String: Any]
   check(selected == expected && wire?["theme"] as? String == theme.rawValue, "only theme changes for \(theme.rawValue)")
   check(try JSONDecoder().decode(Preferences.self, from: data) == expected, "restore \(theme.rawValue) on restart")
  }
  let future = try JSONDecoder().decode(Preferences.self, from: Data(#"{"theme":"solid-new","sidebar":true}"#.utf8))
  check(future.theme == .system && future.sidebar, "unknown saved scheme preserves other options")
  let custom = try updated.applying(["clock": ["font": "serif", "weight": "bold", "width": 150, "transparency": 40, "glass": 90]])
  check(custom.clock == ClockAppearance(font: .serif, weight: .bold, width: 150, transparency: 40, glass: 90), "all clock controls are independent")
  let partial = try custom.applying(["clock": ["width": 80, "glass": 0]])
  check(partial.clock == ClockAppearance(font: .serif, weight: .bold, width: 80, transparency: 40, glass: 0), "partial clock updates preserve font and transparency")
  check(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(partial)) == partial, "clock survives a preferences round trip")
  let damaged = try JSONDecoder().decode(Preferences.self, from: Data(#"{"theme":"dark","clock":{"font":"fake"}}"#.utf8))
  check(damaged.theme == .dark && damaged.clock == ClockAppearance(), "malformed clock cannot reset an unrelated theme")
  let frost = try custom.applying(["startPageFrost": 100])
  check(frost.clockFrost == 100 && frost.clock == custom.clock, "page frost changes clock material without changing the saved face")
  let clear = try frost.applying(["clockUsesPageFrost": false, "clock": ["transparency": 100]])
  check(clear.clockFrost == 0 && clear.startPageFrost == 100, "clear clock can be independent of frosted controls")
  let preset = try clear.applying(["wallpaperPreset": "evening", "wallpaperSeason": "autumn"])
  check(preset.wallpaper.isEmpty && preset.wallpaperPreset == .evening && preset.wallpaperSeason == .autumn, "a preset takes over from an imported file")
  check(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preset)) == preset, "season, preset and both material settings persist")
  let wrong = try JSONDecoder().decode(Preferences.self, from: Data(#"{"theme":"dark","startPageFrost":101,"wallpaperPreset":"bad","wallpaperSeason":0}"#.utf8))
  check(wrong.startPageFrost == 35 && wrong.wallpaperPreset == .automatic && wrong.wallpaperSeason == .automatic && wrong.theme == .dark, "invalid appearance fields recover independently")

  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 10800)!
  func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
   calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
  }
  let automatic = StartWallpaper.automatic
  let months = ["winter","winter","spring","spring","spring","summer","summer","summer","autumn","autumn","autumn","winter"]
  for (i, season) in months.enumerated() {
   for hour in 0..<24 {
    let light = hour < 5 || hour >= 22 ? "night" : hour < 9 ? "dawn" : hour < 18 ? "day" : "evening"
    let current = date(i + 1, 1, hour)
    precondition(automatic.resource(season: .automatic, date: current, calendar: calendar) == season + "-" + light)
   }
  }
  check(automatic.resource(season: .summer, date: date(12, 31, 4, 59), calendar: calendar) == "summer-night", "four local time periods in every month, and a fixed season")
  check(StartWallpaper.dawn.resource(season: .automatic, date: date(6, 1, 21), calendar: calendar) == "summer-dawn", "fixed light follows season")
  check(automatic.nextChange(after: date(5, 31, 23), season: .automatic, calendar: calendar) == date(6, 1, 0), "season rolls at local midnight")
  check(automatic.nextChange(after: date(5, 31, 23), season: .winter, calendar: calendar) == date(6, 1, 5), "fixed season still changes at dawn")
  check(automatic.nextChange(after: date(8, 24, 9), season: .summer, calendar: calendar) == date(8, 24, 18), "next transition is strictly in the future")
  check(StartWallpaper.evening.nextChange(after: date(1,1,7), season: .spring) == nil, "fixed settings have no wallpaper timer")
  check(StartWallpaper.abstract.allSatisfy { $0.resource(season: .spring, date: .now) == $0.rawValue && $0.nextChange(after: .now, season: .automatic) == nil }, "abstract art stays fixed")
  let invalid: [[String: Any]] = [
   ["clock": ["width": 79]], ["clock": ["width": 151]], ["clock": ["width": 80.5]],
   ["clock": ["weight": "outline"]], ["clock": ["transparency": -1]], ["clock": ["transparency": 101]],
   ["clock": ["font": "invalid"]], ["clock": ["glass": 101]], ["clock": ["glass": false]],
   ["clock": ["color": "white"]], ["clock": ["font": NSNull()]],
   ["sidebar": 1], ["showBookmarks": "true"], ["autoTranslate": NSNull()], ["theme": "automatic"],
   ["theme": "solid-"], ["theme": "bright-violet-x"], ["theme": "blue"], ["theme": 1], ["sleepMinutes": 1], ["sleepMinutes": true], ["sleepMinutes": 5.5],
   ["startPageFrost": 101], ["startPageFrost": -1], ["startPageFrost": true],
   ["clockUsesPageFrost": 0], ["wallpaperPreset": "fake"], ["wallpaperSeason": "fall"],
   ["wallpaperPreset": "night", "wallpaper": "/owned/photo.jpg"],
   ["shade": -0.01], ["shade": 0.56], ["shade": Double.nan], ["shade": true],
   ["wallpaper": "relative.png"], ["wallpaper": "https://example.test/a.png"], ["unknown": true],
   ["sidebar": true, "theme": "invalid"], ["tabWrapMode": "other"], ["tabWrapMode": false], ["blurPanels": 1]
  ]
  for (index, patch) in invalid.enumerated() {
   var rejected = false; do { _ = try original.applying(patch) } catch { rejected = true }
   check(rejected && original == Preferences(), "invalid settings patch \(index + 1) is rejected atomically")
  }
  check(try updated.applying(["wallpaper": "", "theme": "system", "shade": 0.0]).wallpaper.isEmpty, "the built-in background and system appearance can be restored")
  let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(updated))
  check(decoded == updated, "settings round-trip without losing a field")
  let legacy = try JSONDecoder().decode(Preferences.self, from: Data("{\"sidebar\":true,\"theme\":\"dark\",\"wallpaper\":\"/tmp/photo.jpg\",\"shade\":0.3,\"showBookmarks\":true,\"sleepMinutes\":30,\"autoTranslate\":false}".utf8))
  check(legacy.sidebar && legacy.theme == .dark && legacy.wallpaper == "/tmp/photo.jpg" && legacy.shade == 0.3 && legacy.showBookmarks && legacy.sleepMinutes == 30 && !legacy.autoTranslate && legacy.restoreSession && legacy.searchEngine == "yandex", "upgrading legacy preferences preserves every previous choice and restores sessions by default")
  check(legacy.startPageFrost == 35 && legacy.clockUsesPageFrost && legacy.wallpaperPreset == .automatic && legacy.wallpaperSeason == .automatic && legacy.wallpaper == "/tmp/photo.jpg", "upgrade keeps the user's wallpaper file")
  check(legacy.clock == ClockAppearance(), "existing preferences get the original clock")
  check(legacy.tabWrapMode == .expand && original.tabWrapMode == .expand && !legacy.blurPanels && !original.blurPanels, "legacy and new profiles expand on wrap")
  let unknownMode = try JSONDecoder().decode(Preferences.self, from: Data(#"{"theme":"dark","tabWrapMode":"future"}"#.utf8))
  check(unknownMode.theme == .dark && unknownMode.tabWrapMode == .expand, "an unknown saved wrap mode does not discard other preferences")
  let startup = try legacy.applying(["restoreSession": false, "homePage": "https://example.test/", "showHomeButton": true, "searchEngine": "duckduckgo"])
  check(!startup.restoreSession && startup.showHomeButton && startup.homePage == "https://example.test/" && startup.searchEngine == "duckduckgo", "startup and search choices persist together")
 }
}
