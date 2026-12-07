import Foundation

struct StartTilePreview: Identifiable, Sendable {
 let id = UUID()
 let profile: String
 let revision: UUID
 let baseline: [StartTile]?
 let source: URL
 let snapshot: YandexTabloSnapshot
}

struct StartTileStore: Sendable {
 let directory: URL
 static var yandexTablo: URL { SessionImportStore.yandexSessions.deletingLastPathComponent().appendingPathComponent("Tablo") }
 private static let storageLimit = 3 * 1024 * 1024

 static func readImport(_ source: URL) throws -> YandexTabloSnapshot {
  guard source.isFileURL else { throw StartTileFailure.invalid }
  let file = source.standardizedFileURL.resolvingSymlinksInPath()
  let data: Data
  do { data = try SessionImportStore.readFile(file, limit: YandexTabloImport.maximumBytes, cancellable: true) }
  catch SessionImportFailure.tooLarge { throw StartTileFailure.tooLarge }
  catch SessionImportFailure.invalid { throw StartTileFailure.invalid }
  let snapshot = try YandexTabloImport.parse(data)
  let favicons = (try? HistoryImport.readFavicons(file.deletingLastPathComponent().appendingPathComponent("Favicons"),
                                                 addresses: snapshot.tiles.map(\.url)) {
   MiniAppFavicon.png($0, maximumSourceDimension: 256)
  }) ?? [:]
  try Task.checkCancellation()
  return .init(tiles: snapshot.tiles.map { tile in
   var tile = tile; tile.favicon = favicons[tile.url]; return tile
  }, skipped: snapshot.skipped)
 }

 func load(_ profile: String) throws -> [StartTile]? {
  let target = try document(profile)
  guard FileManager.default.fileExists(atPath: target.path) else { return nil }
  do {
   let data = try SessionImportStore.readFile(target, limit: Self.storageLimit, cancellable: false)
   let tiles = try JSONDecoder().decode([StartTile].self, from: data)
   try validate(tiles); return tiles
  } catch { throw BrowserFailure(message: "Список плиток не прочитан. Сохранённый файл оставлен для восстановления.") }
 }

 func save(_ tiles: [StartTile], profile: String, replacing baseline: [StartTile]?) throws {
  try validate(tiles)
  guard try load(profile) == baseline else { throw BrowserFailure(message: "Список плиток изменился на диске.") }
  let data = try JSONEncoder().encode(tiles)
  guard data.count <= Self.storageLimit else { throw StartTileFailure.tooLarge }
  try writePrivateProfileData(data, to: document(profile))
 }

 private func document(_ profile: String) throws -> URL {
  guard ["personal", "work", "agent"].contains(profile) else { throw StartTileFailure.invalid }
  return directory.appendingPathComponent("start-tiles-\(profile).json")
 }
 private func validate(_ tiles: [StartTile]) throws {
  guard tiles.count <= StartTile.limit, Set(tiles.map(\.id)).count == tiles.count else { throw StartTileFailure.tooLarge }
  for tile in tiles {
   guard !tile.id.isEmpty, tile.id.utf8.count <= 128, StartTile.webAddress(tile.url) == tile.url,
         StartTile.validTitle(tile.title) == tile.title, (tile.favicon?.count ?? 0) <= 65_536 else {
    throw StartTileFailure.invalid
   }
  }
 }
}

extension BrowserModel {
 var displayedStartTiles: [StartTile] {
  startTiles ?? bookmarks.prefix(12).compactMap {
   guard let address = StartTile.webAddress($0.url) else { return nil }
   return .init(id: $0.id, url: address, title: StartTile.displayTitle($0.title, address: address), pinned: false)
  }
 }
 func restoreStartTiles() {
  pendingStartTileImport = nil; startTileImportRequest = UUID()
  do { startTiles = try StartTileStore(directory: directory).load(profile); startTileStoreError = nil }
  catch { startTiles = nil; startTileStoreError = error.localizedDescription }
 }
 private func ensureStartTileEditing() throws {
  guard !closing, !isTransitioning else { throw BrowserFailure(message: "Дождись смены профиля или завершения работы.") }
  if let startTileStoreError { throw BrowserFailure(message: startTileStoreError) }
 }
 func previewStartTileImport(_ source: URL) async throws -> StartTilePreview {
  try ensureStartTileEditing()
  let owner = profile, baseline = startTiles, revision = sessionImportRevision
  let worker = Task.detached(priority: .userInitiated) { try StartTileStore.readImport(source) }
  let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  try Task.checkCancellation()
  try ensureStartTileEditing()
  guard profile == owner, sessionImportRevision == revision, startTiles == baseline else {
   throw BrowserFailure(message: "Профиль или плитки изменились. Подготовь перенос ещё раз.")
  }
  return .init(profile: owner, revision: revision, baseline: baseline, source: source, snapshot: snapshot)
 }
 func commitStartTileImport(_ preview: StartTilePreview) throws {
  try ensureStartTileEditing()
  guard preview.profile == profile, preview.revision == sessionImportRevision, preview.baseline == startTiles else {
   throw BrowserFailure(message: "Профиль или плитки изменились. Подготовь перенос ещё раз.")
  }
  try setStartTiles(preview.snapshot.tiles)
  pendingStartTileImport = nil
 }
 private func setStartTiles(_ tiles: [StartTile]) throws {
  try ensureStartTileEditing()
  if tiles == startTiles { return }
  try StartTileStore(directory: directory).save(tiles, profile: profile, replacing: startTiles)
  startTiles = tiles
 }
 func editStartTile(id: String?, title: String, url: String) throws {
  let candidate = try MiniApp.address(url)
  guard let address = StartTile.webAddress(candidate) else { throw BrowserFailure(message: "Укажи обычный веб-адрес сайта.") }
  var tiles = displayedStartTiles
  if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, StartTile.validTitle(title) == nil {
   throw BrowserFailure(message: "Введи короткую подпись без переноса строки.")
  }
  let name = StartTile.displayTitle(title, address: address)
  if let id {
   guard let index = tiles.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Плитка уже удалена.") }
   if tiles[index].url != address { tiles[index].favicon = nil }
   tiles[index].url = address; tiles[index].title = name
  } else { tiles.append(.init(id: UUID().uuidString, url: address, title: name, pinned: true)) }
  try setStartTiles(tiles)
 }
 func arrangeStartTile(_ id: String, offset: Int? = nil, pinned: Bool? = nil) throws {
  var tiles = displayedStartTiles
  guard let index = tiles.firstIndex(where: { $0.id == id }) else { throw BrowserFailure(message: "Плитка уже удалена.") }
  if let offset {
   guard offset == -1 || offset == 1 else { throw BrowserFailure(message: "Плитку можно сдвинуть на одну позицию.") }
   let target = min(tiles.count - 1, max(0, index + offset))
   if target != index { let tile = tiles.remove(at: index); tiles.insert(tile, at: target) }
  } else if let pinned { tiles[index].pinned = pinned }
  else { tiles.remove(at: index) }
  try setStartTiles(tiles)
 }
 func startTileCommand(_ arguments: [String: Any]) async throws -> Any {
  func rows(_ tiles: [StartTile]) -> [[String: Any]] {
   tiles.map { ["id": $0.id, "title": $0.title, "url": $0.url, "pinned": $0.pinned, "hasFavicon": $0.favicon != nil] }
  }
  switch arguments["operation"] as? String ?? "list" {
  case "list": return ["profile": profile, "customized": startTiles != nil, "tiles": rows(displayedStartTiles)] as [String: Any]
  case "preview":
   let source: URL
   if let path = arguments["path"] {
    guard let path = path as? String, path.hasPrefix("/") else { throw BrowserFailure(message: "Нужен абсолютный путь к файлу Табло.") }
    source = URL(fileURLWithPath: path)
   } else { source = StartTileStore.yandexTablo }
   let request = UUID(); startTileImportRequest = request; pendingStartTileImport = nil
   let preview = try await previewStartTileImport(source)
   guard request == startTileImportRequest else { throw CancellationError() }
   pendingStartTileImport = preview
   return ["previewID": preview.id.uuidString, "profile": preview.profile, "skipped": preview.snapshot.skipped,
           "tiles": rows(preview.snapshot.tiles)] as [String: Any]
  case "import":
   guard let preview = pendingStartTileImport, arguments["previewID"] as? String == preview.id.uuidString else {
    throw BrowserFailure(message: "Сначала открой предпросмотр переноса Табло.")
   }
   try commitStartTileImport(preview)
   return ["profile": profile, "imported": preview.snapshot.tiles.count, "skipped": preview.snapshot.skipped] as [String: Any]
  case "cancel":
   startTileImportRequest = UUID(); pendingStartTileImport = nil; return ["cancelled": true]
  case "edit":
   guard let url = arguments["url"] as? String, arguments["id"] == nil || arguments["id"] is String else {
    throw BrowserFailure(message: "Нужен адрес плитки.")
   }
   try editStartTile(id: arguments["id"] as? String, title: arguments["title"] as? String ?? "", url: url)
  case "remove", "move", "pin":
   guard let id = arguments["id"] as? String else { throw BrowserFailure(message: "Нужен идентификатор плитки.") }
   switch arguments["operation"] as? String {
   case "move":
    guard let offset = arguments["offset"] as? Int else { throw BrowserFailure(message: "Нужен сдвиг на одну позицию.") }
    try arrangeStartTile(id, offset: offset)
   case "pin":
    guard let pinned = arguments["pinned"] as? Bool else { throw BrowserFailure(message: "Укажи состояние закрепления.") }
    try arrangeStartTile(id, pinned: pinned)
   default: try arrangeStartTile(id)
   }
  default: throw BrowserFailure(message: "Неизвестное действие с плитками.")
  }
  return ["profile": profile, "tiles": rows(displayedStartTiles)] as [String: Any]
 }
}
