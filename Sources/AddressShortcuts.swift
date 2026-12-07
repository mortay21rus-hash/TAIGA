import Foundation

struct AddressShortcut: Codable, Equatable, Sendable {
 let input: String
 let url: String
 let title: String
 let lastAccess: Int64
 let hits: Int64

 var identity: String { input.folding(options: .caseInsensitive, locale: nil) + "\0" + url }
 var destination: String { BrowserAddress.internalDisplayURL(url) ?? url }
 var valid: Bool {
  guard !input.isEmpty, input.utf8.count <= 4096, !input.contains("\0"),
        !title.isEmpty, title.utf8.count <= 16_384, !title.contains("\0"),
        lastAccess > 0, hits > 0,
        let address = BrowserAddress.suggestionURL(url),
        address.user == nil, address.password == nil else { return false }
  return true
 }
}

struct AddressShortcutStore: Sendable {
 static let yandexSource = FileManager.default.homeDirectoryForCurrentUser
  .appendingPathComponent("Library/Application Support/Yandex/YandexBrowser/Default/Shortcuts")
 private static let maximumRows = 20_000
 private static let maximumBytes = 20 * 1024 * 1024
 let directory: URL
 let profile: String

 private func document() throws -> URL {
  guard ["personal", "work", "agent"].contains(profile) else { throw Self.unavailable }
  return directory.appendingPathComponent("address-shortcuts-\(profile).json")
 }

 func load() throws -> [AddressShortcut] {
  let path = try document()
  guard FileManager.default.fileExists(atPath: path.path) else { return [] }
  let metadata = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
  guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
        metadata.fileSize.map({ $0 <= Self.maximumBytes }) == true else { throw Self.unavailable }
  let rows = try JSONDecoder().decode([AddressShortcut].self, from: Data(contentsOf: path))
  try Self.validate(rows)
  return rows
 }

 func save(_ rows: [AddressShortcut]) throws {
  _ = try load()
  try Self.validate(rows)
  let path = try document()
  let data = try JSONEncoder().encode(rows)
  guard data.count <= Self.maximumBytes else { throw Self.unavailable }
  try data.write(to: path, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
 }

 private static func validate(_ rows: [AddressShortcut]) throws {
  guard rows.count <= maximumRows, rows.allSatisfy(\.valid),
        Set(rows.map(\.identity)).count == rows.count else { throw unavailable }
 }

 private static var unavailable: BrowserFailure { .init(message: "Хранилище подсказок недоступно.") }

 static func readSource(_ source: URL) throws -> (rows: [AddressShortcut], skipped: Int) {
  let file = source.standardizedFileURL.resolvingSymlinksInPath()
  let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
  guard metadata.isRegularFile == true, metadata.fileSize.map({ $0 <= maximumBytes }) == true else { throw unavailable }
  let database = try HistoryReadConnection(file)
  guard try database.isOrdinaryTable("omni_box_shortcuts") else {
   throw BrowserFailure(message: "В файле нет подсказок адресной строки.")
  }
  var rows: [AddressShortcut] = [], seen: Set<String> = [], total = 0
  try database.rows("""
   SELECT text, url, description, contents, last_access_time, number_of_hits
   FROM omni_box_shortcuts
   ORDER BY last_access_time DESC, number_of_hits DESC, id
   LIMIT \(maximumRows + 1)
   """) { row in
   total += 1
   guard total <= maximumRows else { throw unavailable }
   guard let input = row.shortText(0)?.trimmingCharacters(in: .whitespacesAndNewlines),
         let url = row.shortText(1), let lastAccess = try? row.integer(4),
         let hits = try? row.integer(5) else { return }
   let item = AddressShortcut(input: input, url: url, title: row.shortText(2) ?? row.shortText(3) ?? url,
                              lastAccess: lastAccess, hits: hits)
   if item.valid && seen.insert(item.identity).inserted { rows.append(item) }
  }
  return (rows, total - rows.count)
 }
}

extension BrowserModel {
 private var addressShortcutStore: AddressShortcutStore { .init(directory: directory, profile: profile) }

 func restoreAddressShortcuts() {
  addressShortcuts = AppConfiguration.isPrivate ? [] : (try? addressShortcutStore.load()) ?? []
 }

 func importAddressShortcuts(from source: URL) async throws -> [String: Int] {
  guard source.isFileURL, !AppConfiguration.isPrivate, !closing, !isTransitioning else { throw CancellationError() }
  let owner = profile, generation = engineControlGeneration, baseline = addressShortcuts
  let task = Task.detached(priority: .userInitiated) { try AddressShortcutStore.readSource(source) }
  let imported = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
  try Task.checkCancellation()
  guard profile == owner, generation == engineControlGeneration, addressShortcuts == baseline,
        !isTransitioning, !closing else { throw CancellationError() }
  let existing = Set(baseline.map(\.identity))
  let new = imported.rows.filter { !existing.contains($0.identity) }
  if !new.isEmpty {
   let next = baseline + new
   try addressShortcutStore.save(next)
   addressShortcuts = next
  }
  return ["added": new.count, "count": addressShortcuts.count, "skipped": imported.skipped]
 }

 func clearAddressShortcuts() throws {
  guard !AppConfiguration.isPrivate, !closing, !isTransitioning else { throw CancellationError() }
  if !addressShortcuts.isEmpty {
   try addressShortcutStore.save([])
   addressShortcuts = []
  }
 }

 func savedAddressSuggestions(_ text: String) -> [AddressSuggestion] {
  guard preferences.localSuggestions, !AppConfiguration.isPrivate else { return [] }
  let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !needle.isEmpty, needle.utf8.count <= 4096 else { return [] }
  let matches = addressShortcuts.filter {
   $0.input.range(of: needle, options: [.anchored, .caseInsensitive]) != nil
  }.sorted {
   let firstExact = $0.input.caseInsensitiveCompare(needle) == .orderedSame
   let secondExact = $1.input.caseInsensitiveCompare(needle) == .orderedSame
   if firstExact != secondExact { return firstExact }
   return ($0.hits, $0.lastAccess) > ($1.hits, $1.lastAccess)
  }
  var seen: Set<String> = []
  return matches.filter { seen.insert($0.url).inserted }.prefix(8).map { shortcut in
   let open = tabs.first { $0.url == shortcut.url }
   return AddressSuggestion(title: open?.title ?? shortcut.title, url: shortcut.destination, tabID: open?.id, bookmark: false)
  }
 }

 func addressShortcutCommand(_ fields: [String: Any]) async throws -> [String: Any] {
  let operation = fields["operation"] as? String ?? "status"
  switch operation {
  case "status":
   return ["profile": profile, "count": addressShortcuts.count]
  case "matches":
   guard let query = fields["query"] as? String, query.utf8.count <= 4096 else {
    throw BrowserFailure(message: "Укажи запрос для адресной строки.")
   }
   let rows = savedAddressSuggestions(query).map { ["url": $0.url, "title": $0.title] }
   return ["profile": profile, "items": rows]
  case "import":
   guard fields["profile"] as? String == profile,
         let path = fields["source"] as? String, path.hasPrefix("/") else {
    throw BrowserFailure(message: "Укажи текущий профиль и путь к файлу Shortcuts.")
   }
   return try await importAddressShortcuts(from: URL(fileURLWithPath: path))
  case "clear":
   guard fields["profile"] as? String == profile else {
    throw BrowserFailure(message: "Укажи текущий профиль.")
   }
   try clearAddressShortcuts()
   return ["profile": profile, "count": 0]
  default:
   throw BrowserFailure(message: "Неизвестное действие для сохранённых подсказок.")
  }
 }
}
