import Foundation

@main struct StartTileImportTests {
 static func number(_ value: UInt64) -> Data {
  var value = value, output = Data()
  while value >= 128 { output.append(UInt8(value & 127) | 128); value >>= 7 }
  output.append(UInt8(value)); return output
 }
 static func field(_ id: UInt64, _ bytes: Data) -> Data {
  number(id << 3 | 2) + number(UInt64(bytes.count)) + bytes
 }
 static func text(_ id: UInt64, _ string: String) -> Data { field(id, Data(string.utf8)) }
 static func scalar(_ id: UInt64, _ value: UInt64) -> Data { number(id << 3) + number(value) }
 static func tile(_ url: String, _ title: String = "", cachedTitle: String = "", pinned: Bool) -> Data {
  field(2, field(1, text(1, url) + scalar(2, pinned ? 1 : 0) + text(3, title)
                    + field(18, text(1, cachedTitle) + field(33, Data([0xff, 0, 0xff])))))
 }
 static func main() throws {
  func check(_ value: @autoclosure () -> Bool, _ message: String) {
   precondition(value(), message); print("PASS \(message)")
  }
  let head = scalar(1, 2)
  let good = head + tile("https://first.test/", " Мой сайт ", cachedTitle: "Cache", pinned: true)
   + field(3, text(1, "https://not-on-the-start-page.test/"))
   + field(2, field(2, text(2, "Папка")))
   + tile("https://second.test/page", cachedTitle: "Вторая", pinned: false)
   + tile("https://user:password@ignored.test/", pinned: false)
   + tile("https://third.test/", pinned: true)
  let snapshot = try YandexTabloImport.parse(good)
  check(snapshot.tiles.map(\.url) == ["https://first.test/", "https://second.test/page", "https://third.test/"],
        "Tablo imports visible web tiles in file order and skips unrelated rows")
  check(snapshot.tiles.map(\.title) == ["Мой сайт", "Вторая", "third.test"] && snapshot.tiles.map(\.pinned) == [true, false, true],
        "custom titles, cached titles, host fallbacks and pins are retained")
  check(snapshot.skipped == 2, "folder and address with credentials are counted as skipped")
  let formatted = "Подпись\u{200E} сайта"
  let formattedSnapshot = try YandexTabloImport.parse(head + tile("https://format.test/", cachedTitle: formatted, pinned: true))
  check(formattedSnapshot.tiles[0].title == formatted && StartTile.validTitle("Первая\nВторая") == nil,
        "direction marks survive in Unicode labels and embedded line breaks are rejected")
  let repeated = try YandexTabloImport.parse(good)
  check(repeated == snapshot, "an unchanged Tablo snapshot preserves tile identities")
  for bad in [Data(), scalar(1, 3) + tile("https://example.test/", pinned: true),
              good.dropLast(), head + field(2, field(99, Data()))] {
   do { _ = try YandexTabloImport.parse(bad); fatalError("invalid Tablo accepted") } catch {}
  }
  print("PASS unsupported Tablo versions, truncated messages and unknown visible records fail closed")
 }
}
