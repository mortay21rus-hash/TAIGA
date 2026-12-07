import Foundation

struct MiniApp: Codable, Equatable, Identifiable, Sendable {
 static let dividerWidth: Double = 12
 static let minimumWidth: Double = 320 + dividerWidth
 static func panelWidth(_ width: Double) -> Double { min(900, max(minimumWidth, width)) }
 let id: String
 var title: String
 var url: String
 var width: Double = 400
 var startsInBackground = false
 init(id: String, title: String, url: String, width: Double = 400) { self.id = id; self.title = title; self.url = url; self.width = width }
 private enum CodingKeys: String, CodingKey { case id, title, url, width, startsInBackground }
 init(from decoder: Decoder) throws {
  let values = try decoder.container(keyedBy: CodingKeys.self)
  id = try values.decode(String.self, forKey: .id); title = try values.decode(String.self, forKey: .title); url = try values.decode(String.self, forKey: .url)
  width = try values.decodeIfPresent(Double.self, forKey: .width) ?? 400
  startsInBackground = try values.decodeIfPresent(Bool.self, forKey: .startsInBackground) ?? false
 }
 static func isBackgroundService(_ id: String) -> Bool { MiniAppLibrary.defaults.apps.contains { $0.id == id } }
 var symbol: String {
  switch id { case "telegram": "paperplane.fill"; case "max": "message.fill"; case "yandex-mail": "envelope.fill"; default: "globe" }
 }
 static func address(_ value: String) throws -> String {
  let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
  let candidate = raw.contains(":") ? raw : "https://" + raw
  guard candidate.utf8.count <= 4096, !candidate.contains("\0"),
        let parts = URLComponents(string: candidate), let scheme = parts.scheme?.lowercased(),
        ["https", "http"].contains(scheme), let host = parts.host, !host.isEmpty,
        !host.contains(where: { $0.isWhitespace }), parts.user == nil, parts.password == nil,
        let url = parts.url else { throw MiniAppError(message: "Укажи адрес сайта http:// или https:// без логина и пароля в ссылке.") }
  return url.absoluteString
 }
}
struct MiniAppError: LocalizedError {
 let message: String
 var errorDescription: String? { message }
}
enum AssistantPreset: String, CaseIterable {
 case chatgpt, alice, gigachat, grok, claude, qwen, kimi

 // A colon is outside the ID alphabet of saved website mini-apps.
 var id: String { self == .chatgpt ? rawValue : "assistant:\(rawValue)" }
 var iconName: String {
  switch self {
  case .chatgpt: "ChatGPT"
  case .gigachat: "GigaChat"
  default: rawValue.capitalized
  }
 }
 func app(width: Double) -> MiniApp {
  let url: String
  switch self {
  case .chatgpt: url = AppConfiguration.chatGPTURL
  case .alice: url = "https://alice.yandex.ru/"
  case .gigachat: url = "https://giga.chat/"
  case .grok: url = "https://grok.com/"
  case .claude: url = "https://claude.ai/"
  case .qwen: url = "https://chat.qwen.ai/"
  case .kimi: url = "https://www.kimi.com/"
  }
  return MiniApp(id: id, title: self == .alice ? "Алиса AI" : iconName, url: url, width: width)
 }
}
struct MiniAppLibrary: Codable, Equatable, Sendable {
 var version = 1
 var showRail = true
 var preferVoice = true
 var chatWidth: Double = 400
 var apps: [MiniApp]
 private(set) var assistantID = AssistantPreset.chatgpt.id
 init(apps: [MiniApp]) { self.apps = apps }
 private enum CodingKeys: String, CodingKey { case version, showRail, preferVoice, chatWidth, apps, assistantID }
 init(from decoder: Decoder) throws {
  let values = try decoder.container(keyedBy: CodingKeys.self)
  version = try values.decode(Int.self, forKey: .version); apps = try values.decode([MiniApp].self, forKey: .apps)
  showRail = try values.decodeIfPresent(Bool.self, forKey: .showRail) ?? true
  preferVoice = try values.decodeIfPresent(Bool.self, forKey: .preferVoice) ?? true
  chatWidth = try values.decodeIfPresent(Double.self, forKey: .chatWidth) ?? 400
  if let id = try values.decodeIfPresent(String.self, forKey: .assistantID),
     assistantOptions.contains(where: { $0.id == id }) { assistantID = id }
 }
 var assistantPresets: [MiniApp] { AssistantPreset.allCases.map { $0.app(width: chatWidth) } }
 var assistantOptions: [MiniApp] { assistantPresets + apps }
 var websiteApps: [MiniApp] { apps + assistantPresets.filter { $0.id != AssistantPreset.chatgpt.id } }
 var assistant: MiniApp { assistantOptions.first { $0.id == assistantID } ?? AssistantPreset.chatgpt.app(width: chatWidth) }
 func selectingAssistant(_ id: String) throws -> Self {
  guard assistantOptions.contains(where: { $0.id == id }) else { throw MiniAppError(message: "Нейросеть недоступна.") }
  var next = self; next.assistantID = id; return next
 }
 func addingAssistant(title: String, url: String) throws -> Self {
  var next = try adding(title: title, url: url)
  if let app = next.apps.last { next.assistantID = app.id }
  return next
 }
 func removing(_ id: String) -> Self {
  var next = self
  next.apps.removeAll { $0.id == id }
  if next.assistantID == id { next.assistantID = AssistantPreset.chatgpt.id }
  return next
 }
 static let defaults = MiniAppLibrary(apps: [
  .init(id: "telegram", title: "Telegram", url: "https://web.telegram.org/a/"),
  .init(id: "max", title: "MAX", url: "https://web.max.ru/"),
  .init(id: "yandex-mail", title: "Яндекс Почта", url: "https://mail.yandex.ru/touch/")
 ])
 func validate() throws {
  guard version == 1, apps.count <= 16, Set(apps.map(\.id)).count == apps.count, chatWidth.isFinite, (280...900).contains(chatWidth) else { throw MiniAppError(message: "Некорректный список мини-приложений.") }
  for app in apps {
   guard !app.id.isEmpty, app.id != "chatgpt", app.id.utf8.count <= 64, app.width.isFinite, (280...900).contains(app.width),
         !app.startsInBackground || MiniApp.isBackgroundService(app.id),
         app.id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }),
         !app.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, app.title.utf8.count <= 160,
         try MiniApp.address(app.url) == app.url else { throw MiniAppError(message: "Проверь название и адрес мини-приложения.") }
  }
 }
 func adding(title: String, url: String) throws -> Self {
  var next = self
  next.apps.append(.init(id: UUID().uuidString.lowercased(), title: title.trimmingCharacters(in: .whitespacesAndNewlines), url: try MiniApp.address(url)))
  try next.validate(); return next
 }
 func moving(_ id: String, by offset: Int) throws -> Self {
  guard let from = apps.firstIndex(where: { $0.id == id }) else { throw MiniAppError(message: "Мини-приложение удалено.") }
  var next = self; let app = next.apps.remove(at: from)
  next.apps.insert(app, at: min(next.apps.count, max(0, from + offset)))
  return next
 }
}
enum MiniAppStore {
 static func load(_ url: URL) throws -> MiniAppLibrary {
  guard FileManager.default.fileExists(atPath: url.path) else { return .defaults }
  guard let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber, size.intValue <= 131_072 else { throw MiniAppError(message: "Файл мини-приложений слишком большой.") }
  let value = try JSONDecoder().decode(MiniAppLibrary.self, from: Data(contentsOf: url))
  try value.validate(); return value
 }
 static func save(_ value: MiniAppLibrary, to url: URL) throws {
  try value.validate()
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  try JSONEncoder().encode(value).write(to: url, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
 }
}
