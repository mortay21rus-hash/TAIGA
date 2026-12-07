import Foundation

enum SessionImportFixture {
 static func int(_ value: Int32) -> Data {
  let n = UInt32(bitPattern: value)
  return Data((0..<4).map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) })
 }
 static func pair(_ a: Int32, _ b: Int32) -> Data { int(a) + int(b) }
 static func int64(_ value: Int64) -> Data {
  let bits = UInt64(bitPattern: value)
  return Data((0..<8).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) })
 }
 static func command(_ id: UInt8, _ payload: Data = Data()) -> Data {
  let n = payload.count + 1
  return Data([UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8), id]) + payload
 }
 static func string(_ value: String, utf16: Bool = false) -> Data {
  let bytes = utf16 ? Data(value.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }) : Data(value.utf8)
  return int(Int32(utf16 ? value.utf16.count : bytes.count)) + bytes + Data(repeating: 0, count: (4 - bytes.count % 4) % 4)
 }
 static func navigation(_ tab: Int32, _ index: Int32, _ url: String, _ title: String = "Страница 🌲", flags: Int32? = 0, commandID: UInt8 = 6) -> Data {
  var body = pair(tab, index) + string(url) + string(title, utf16: true) + int(4) + Data([255, 254, 0, 128]) + int(0)
  if let flags { body += int(flags) }
  return command(commandID, int(Int32(body.count)) + body)
 }
 static func window(_ id: Int32, type: Int32 = 0) -> Data { command(9, pair(id, type)) }
 static func tab(_ id: Int32, window: Int32 = 10, index: Int32 = 0, url: String = "https://example.test/") -> Data {
  command(0, pair(window, id)) + command(2, pair(id, index)) + navigation(id, 0, url) + command(7, pair(id, 0))
 }
 static func file(_ commands: Data, version: Int32 = 102, marker: Bool = true) -> Data {
  Data("SNSS".utf8) + int(version) + commands + (marker ? command(255) : Data())
 }
 static func closedTab(_ id: Int32, selected: Int32 = 0, timestamp: Int64 = 13_400_000_000_000_000) -> Data {
  command(4, pair(id, selected) + int64(timestamp))
 }
 static func closedWindow(_ id: Int32, count: Int32) -> Data {
  let bounds = pair(0, 0) + pair(1200, 800)
  let body = pair(id, 0) + int(count) + int64(13_400_000_000_000_001) + bounds + int(0) + string("") + int(0)
  return command(9, int(Int32(body.count)) + body)
 }
}
