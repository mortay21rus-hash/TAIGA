import Foundation

struct ReaderPreferences: Codable, Equatable, Sendable {
 enum Paper: String, Codable, CaseIterable, Sendable { case automatic, light, sepia, dark }
 enum Typeface: String, Codable, CaseIterable, Sendable { case system, serif }
 var paper: Paper = .automatic
 var typeface: Typeface = .system
 var fontSize = 18
 var width = 800
 var lineHeight = 1.7
 func validate() throws {
  guard (14...32).contains(fontSize), [600, 800, 1000].contains(width), lineHeight.isFinite, (1.3...2.2).contains(lineHeight) else {
   throw BrowserFailure(message: "Неверные параметры режима чтения")
  }
 }
 func applying(_ fields: [String: Any]) throws -> Self {
  guard !fields.values.contains(where: { $0 is NSNull }), Set(fields.keys).isSubset(of: ["paper", "typeface", "fontSize", "width", "lineHeight"]), JSONSerialization.isValidJSONObject(fields) else {
   throw BrowserFailure(message: "Неизвестная или пустая настройка чтения")
  }
  guard var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] else { throw BrowserFailure(message: "Не удалось прочитать настройки чтения") }
  object.merge(fields) { _, value in value }
  let value: Self
  do { value = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: object)) }
  catch { throw BrowserFailure(message: "Неверный тип значения настройки чтения") }
  try value.validate(); return value
 }
}

@MainActor private enum PrivateReaderPreferences { static var value = ReaderPreferences() }

extension BrowserModel {
 func readerPreferences() throws -> ReaderPreferences {
  if AppConfiguration.isPrivate { return PrivateReaderPreferences.value }
  let file = directory.appendingPathComponent("reader-\(profile).json")
  guard FileManager.default.fileExists(atPath: file.path) else { return ReaderPreferences() }
  let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
  guard size <= 65_536 else { throw BrowserFailure(message: "Файл настроек чтения слишком большой") }
  let value = try JSONDecoder().decode(ReaderPreferences.self, from: Data(contentsOf: file))
  try value.validate(); return value
 }
 func saveReaderPreferences(_ value: ReaderPreferences) throws {
  guard !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись смены профиля") }
  try value.validate()
  if AppConfiguration.isPrivate { PrivateReaderPreferences.value = value }
  else {
   let file = directory.appendingPathComponent("reader-\(profile).json")
   try JSONEncoder().encode(value).write(to: file, options: .atomic)
   try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }
  guard let tab = current, canUsePageTools else { return }
  let instance = tab.instance
  Task {
   do { _ = try await readerCommand(instance, preferences: value, updateOnly: true) }
   catch is CancellationError { }
   catch { if liveInstances.contains(instance) { status = "Настройки чтения сохранены. Открой режим чтения заново." } }
  }
 }
}
