import Foundation
import CryptoKit

struct StartTile: Codable, Equatable, Identifiable, Sendable {
 let id: String
 var url: String
 var title: String
 var pinned: Bool
 var favicon: Data? = nil

 static let limit = 24
 static func webAddress(_ raw: String) -> String? {
  guard let parts = URLComponents(string: raw), let url = parts.url,
        let entry = NavigationTrail.Entry(url: url.absoluteString, title: "") else { return nil }
  return entry.url
 }
 static func validTitle(_ raw: String) -> String? {
  let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !name.isEmpty, name.utf8.count <= 512,
        !name.unicodeScalars.contains(where: {
         let category = $0.properties.generalCategory
         return category == .control || category == .lineSeparator || category == .paragraphSeparator
        }) else { return nil }
  return name
 }
 static func displayTitle(_ raw: String, address: String) -> String {
  validTitle(raw) ?? URL(string: address)?.host ?? "Сайт"
 }
}

enum StartTileFailure: LocalizedError {
 case invalid, version, tooLarge, empty
 var errorDescription: String? {
  switch self {
  case .invalid: "Файл Табло повреждён или содержит неподдерживаемые данные."
  case .version: "Эта версия файла Табло пока не поддерживается."
  case .tooLarge: "Файл Табло слишком большой или в нём больше 24 плиток."
  case .empty: "В файле Табло нет сайтов, которые можно перенести."
  }
 }
}

struct YandexTabloSnapshot: Equatable, Sendable {
 let tiles: [StartTile]
 let skipped: Int
}

enum YandexTabloImport {
 static let maximumBytes = 8 * 1024 * 1024

 static func parse(_ data: Data) throws -> YandexTabloSnapshot {
  guard data.count <= maximumBytes else { throw StartTileFailure.tooLarge }
  var reader = TabloWire(data), version: UInt64?, tiles: [StartTile] = [], skipped = 0
  while let field = try reader.next() {
   try Task.checkCancellation()
   switch field.id {
   case 1:
    guard version == nil, case .number(let value) = field.value else { throw StartTileFailure.invalid }
    version = value
   case 2:
    guard tiles.count + skipped < StartTile.limit else { throw StartTileFailure.tooLarge }
    guard case .bytes(let wrapper) = field.value else { throw StartTileFailure.invalid }
    if let tile = try visibleTile(data.subdata(in: wrapper), position: tiles.count + skipped) { tiles.append(tile) }
    else { skipped += 1 }
   default: break // Suggestions, blocked tiles and other browser metadata.
   }
  }
  guard version == 2 else { throw StartTileFailure.version }
  guard !tiles.isEmpty else { throw StartTileFailure.empty }
  return .init(tiles: tiles, skipped: skipped)
 }

 private static func visibleTile(_ data: Data, position: Int) throws -> StartTile? {
  var wrapper = TabloWire(data)
  guard let item = try wrapper.next(), case .bytes(let payload) = item.value, try wrapper.next() == nil else {
   throw StartTileFailure.invalid
  }
  if item.id == 2 { return nil } // Folder wrapper in version 2.
  guard item.id == 1 else { throw StartTileFailure.invalid }
  var fields = TabloWire(data.subdata(in: payload))
  var url: String?, title: String?, cached: String?, pinned: Bool?
  while let field = try fields.next() {
   switch (field.id, field.value) {
   case (1, .bytes(let range)):
    guard url == nil, let text = fields.text(range, limit: 4096) else { throw StartTileFailure.invalid }
    url = text
   case (2, .number(let value)):
    guard pinned == nil, value <= 1 else { throw StartTileFailure.invalid }
    pinned = value == 1
   case (3, .bytes(let range)): title = fields.text(range, limit: 512).flatMap(StartTile.validTitle)
   case (18, .bytes(let range)): cached = try? cachedLabel(fields.data.subdata(in: range))
   default: break
   }
  }
  guard let url else { throw StartTileFailure.invalid }
  guard let address = StartTile.webAddress(url) else { return nil }
  let digest = SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
  return .init(id: "tablo-\(position)-\(digest)", url: address,
               title: StartTile.displayTitle(title ?? cached ?? "", address: address), pinned: pinned ?? false)
 }

 private static func cachedLabel(_ data: Data) throws -> String? {
  var reader = TabloWire(data)
  while let field = try reader.next() {
   if field.id == 1, case .bytes(let range) = field.value {
    return reader.text(range, limit: 512).flatMap(StartTile.validTitle)
   }
  }
  return nil
 }
}

private struct TabloWire {
 enum Value { case number(UInt64), bytes(Range<Int>), fixed }
 struct Field { let id: UInt64; let value: Value }
 let data: Data
 private var offset = 0
 init(_ data: Data) { self.data = data }
 mutating func next() throws -> Field? {
  guard offset < data.count else { return nil }
  let tag = try number(), id = tag >> 3
  guard id > 0, id < (1 << 29) else { throw StartTileFailure.invalid }
  switch tag & 7 {
  case 0: return Field(id: id, value: .number(try number()))
  case 1: _ = try take(8); return Field(id: id, value: .fixed)
  case 2: return Field(id: id, value: .bytes(try take(number())))
  case 5: _ = try take(4); return Field(id: id, value: .fixed)
  default: throw StartTileFailure.invalid
  }
 }
 func text(_ range: Range<Int>, limit: Int) -> String? {
  guard range.count <= limit else { return nil }
  return String(data: data.subdata(in: range), encoding: .utf8)
 }
 private mutating func take(_ count: UInt64) throws -> Range<Int> {
  guard count <= UInt64(data.count - offset) else { throw StartTileFailure.invalid }
  let start = offset; offset += Int(count); return start..<offset
 }
 private mutating func number() throws -> UInt64 {
  var value: UInt64 = 0
  for shift in stride(from: 0, through: 63, by: 7) {
   guard offset < data.count else { throw StartTileFailure.invalid }
   let byte = data[offset]; offset += 1
   guard shift < 63 || byte <= 1 else { throw StartTileFailure.invalid }
   value |= UInt64(byte & 127) << shift
   if byte & 128 == 0 { return value }
  }
  throw StartTileFailure.invalid
 }
}
