import Foundation

enum AppConfiguration {
 static let chatGPTURL = "https://chatgpt.com/?temporary-chat=true"
 static let privateSessionID: UUID? = ProcessInfo.processInfo.arguments.compactMap { argument in
  argument.hasPrefix("--taiga-private-session=") ? UUID(uuidString: String(argument.dropFirst("--taiga-private-session=".count))) : nil
 }.first
 static var isPrivate: Bool { privateSessionID != nil }
 static func privateDirectory(_ id: UUID) -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("taiga-private-" + id.uuidString, isDirectory: true)
 }
 static let isDedicatedAgent = Bundle.main.bundleIdentifier == "app.taiga.browser.agent"
 static var dataDirectory: URL {
  if let id = privateSessionID { return privateDirectory(id) }
  if let override = ProcessInfo.processInfo.environment["TAIGA_DATA_DIR"], !override.isEmpty { return URL(fileURLWithPath: override, isDirectory: true) }
  let name = Bundle.main.object(forInfoDictionaryKey: "TAIGASupportFolder") as? String
    ?? (Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true ? "TAIGA Development" : "TAIGA")
  return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
 }
 static var defaults: UserDefaults {
  if let suite = ProcessInfo.processInfo.environment["TAIGA_DEFAULTS_SUITE"] { return UserDefaults(suiteName: suite) ?? .standard }
  return .standard
 }
}

/// Chromium and AppKit both select their language once at process startup.
enum BrowserUI {
 static let languageKey = "TAIGA.interfaceLanguage"
 static let english = AppConfiguration.defaults.string(forKey: languageKey) == "en"
 static let locale = Locale(identifier: english ? "en" : "ru")
 private static let englishBundle = Bundle.main.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init(url:))

 static func string(_ source: String) -> String {
  guard english, let bundle = englishBundle else { return source }
  return bundle.localizedString(forKey: source, value: source, table: nil)
 }
}
