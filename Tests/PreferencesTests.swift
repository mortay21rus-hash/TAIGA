import Foundation
@main struct PreferencesTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let original = Preferences()
  let patch: [String: Any] = ["sidebar": true, "theme": "dark", "showBookmarks": true, "autoTranslate": false, "sleepMinutes": 30, "shade": 0.4, "wallpaper": "/tmp/TAIGA test.png"]
  let updated = try original.applying(patch)
  check(updated.sidebar && updated.theme == "dark" && updated.showBookmarks && !updated.autoTranslate && updated.sleepMinutes == 30 && updated.shade == 0.4 && updated.wallpaper == "/tmp/TAIGA test.png", "all native settings can be updated together")
  check(try updated.applying([:]) == updated, "reading settings preserves all values")
  check(original == Preferences(), "applying a patch leaves the previous value unchanged")
  let invalid: [[String: Any]] = [
   ["sidebar": 1], ["showBookmarks": "true"], ["autoTranslate": NSNull()], ["theme": "automatic"],
   ["theme": 1], ["sleepMinutes": 1], ["sleepMinutes": true], ["sleepMinutes": 5.5],
   ["shade": -0.01], ["shade": 0.56], ["shade": Double.nan], ["shade": true],
   ["wallpaper": "relative.png"], ["wallpaper": "https://example.test/a.png"], ["unknown": true],
   ["sidebar": true, "theme": "invalid"]
  ]
  for (index, patch) in invalid.enumerated() {
   var rejected = false; do { _ = try original.applying(patch) } catch { rejected = true }
   check(rejected && original == Preferences(), "invalid settings patch \(index + 1) is rejected atomically")
  }
  check(try updated.applying(["wallpaper": "", "theme": "system", "shade": 0.0]).wallpaper.isEmpty, "the built-in background and system appearance can be restored")
  let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(updated))
  check(decoded == updated, "settings round-trip without losing a field")
  let legacy = try JSONDecoder().decode(Preferences.self, from: Data("{\"sidebar\":true,\"theme\":\"dark\",\"wallpaper\":\"/tmp/photo.jpg\",\"shade\":0.3,\"showBookmarks\":true,\"sleepMinutes\":30,\"autoTranslate\":false}".utf8))
  check(legacy.sidebar && legacy.theme == "dark" && legacy.wallpaper == "/tmp/photo.jpg" && legacy.shade == 0.3 && legacy.showBookmarks && legacy.sleepMinutes == 30 && !legacy.autoTranslate && legacy.restoreSession && legacy.searchEngine == "yandex", "upgrading legacy preferences preserves every previous choice and restores sessions by default")
  let startup = try legacy.applying(["restoreSession": false, "homePage": "https://example.test/", "showHomeButton": true, "searchEngine": "duckduckgo"])
  check(!startup.restoreSession && startup.showHomeButton && startup.homePage == "https://example.test/" && startup.searchEngine == "duckduckgo", "startup and search choices persist together")
 }
}
