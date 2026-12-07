import Foundation
import CryptoKit

struct ImportedSessionTab: Equatable, Identifiable, Sendable {
 let id: String
 let sourceTabID: Int
 let sourceWindowID: Int
 let url: String
 let title: String
 let pinned: Bool
 let navigationTrail: NavigationTrail?
}
struct ImportedBrowserSession: Equatable, Sendable {
 let tabs: [ImportedSessionTab]
 let selectedID: String?
 let windowCount: Int
 let skippedTabs: Int
 let ignoredCommands: [Int: Int]
 var sessionStorageBindings: [String: String] = [:]
}
enum SessionImportFailure: LocalizedError {
 case invalid, tooLarge, unsupportedVersion(Int), unsupportedCommand(Int), noTabs
 var errorDescription: String? {
  switch self {
  case .invalid: "Файл сессии повреждён или записан не полностью. Закрой исходный браузер и повтори перенос."
  case .tooLarge: "Файл сессии больше 64 МБ или содержит слишком много записей."
  case .unsupportedVersion(let version): "Этот формат сессии пока не поддерживается (версия \(version)). Зашифрованные сессии не расшифровываются этим импортом."
  case .unsupportedCommand: "В сессии есть неподдерживаемые данные. Частичный перенос отменён."
  case .noTabs: "В сессии не найдены поддерживаемые открытые вкладки."
  }
 }
}

// SNSS command and Pickle layouts follow Chromium's session_service_commands
// and serialized_navigation_entry. Yandex 102 additionally carries its own
// explicitly listed metadata; it is not treated as an arbitrary Chrome file.
enum ChromiumSessionImport {
 static let maximumBytes = 64 * 1024 * 1024
 private struct Navigation {
  let url: String; let title: String; let portable: Bool
  var portableEntry: NavigationTrail.Entry? { portable ? .init(url: url, title: title) : nil }
 }
 private struct Tab {
  var window: Int?
  var position = 0
  var selected = -1
  var pinned = false
  var storageNamespace: String?
  var navigations: [Int: Navigation] = [:]
 }
 private struct Window { var type = 0; var selected = 0 }

 static func parse(_ data: Data, sourceID: String, includeStorageBindings: Bool = false) throws -> ImportedBrowserSession {
  var (reader, version) = try openSession(data, sourceID: sourceID)
  var tabs: [Int: Tab] = [:], windows: [Int: Window] = [:], closedWindows = Set<Int>()
  var activeWindow: Int?, marker = false, records = 0, replayWork = 0, ignored: [Int: Int] = [:]
  let standardMetadata: Set<Int> = [10, 13, 14, 15, 18, 19, 21, 23, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37]
  let yandexMetadata: Set<Int> = [100, 105, 106, 107, 108, 113, 114, 115, 116]
  while !reader.finished {
   try Task.checkCancellation()
   records += 1
   guard records <= 200_000 else { throw SessionImportFailure.tooLarge }
   let size = try reader.short()
   guard size >= 1 else { throw SessionImportFailure.invalid }
   let command = Int(try reader.byte())
   var payload = SessionBytes(try reader.bytes(size - 1))
   switch command {
   case 0:
    try payload.requireSize(8)
    let window = try identity(payload.int()), tab = try identity(payload.int())
    tabs[tab, default: Tab()].window = window
   case 2:
    try payload.requireSize(8)
    let tab = try identity(payload.int()), index = try payload.int()
    guard index >= 0 else { throw SessionImportFailure.invalid }
    tabs[tab, default: Tab()].position = index
   case 5:
    try payload.requireSize(8)
    let tab = try identity(payload.int()), index = try payload.int()
    guard index >= 0 else { throw SessionImportFailure.invalid }
    var state = tabs[tab, default: Tab()]
    replayWork += state.navigations.count
    guard replayWork <= 5_000_000 else { throw SessionImportFailure.tooLarge }
    state.navigations = state.navigations.filter { $0.key < index }; tabs[tab] = state
   case 6:
    let (tab, index, navigation) = try readNavigation(&payload)
    tabs[tab, default: Tab()].navigations[index] = navigation
   case 7:
    try payload.requireSize(8)
    let tab = try identity(payload.int()), index = try payload.int()
    guard index >= -1 else { throw SessionImportFailure.invalid }
    tabs[tab, default: Tab()].selected = index
   case 8, 9:
    try payload.requireSize(8)
    let window = try identity(payload.int()), value = try payload.int()
    if command == 8 { windows[window, default: Window()].selected = value }
    else { windows[window, default: Window()].type = value }
   case 11, 24:
    try payload.requireSize(command == 11 ? 8 : 12)
    let tab = try identity(payload.int())
    let first = command == 11 ? 0 : try payload.int(), count = try payload.int()
    guard first >= 0, count > 0, first <= Int(Int32.max) - count else { throw SessionImportFailure.invalid }
    var state = tabs[tab, default: Tab()]
    replayWork += state.navigations.count
    guard replayWork <= 5_000_000 else { throw SessionImportFailure.tooLarge }
    if state.selected >= first && state.selected < first + count { state.selected = first - 1 }
    else if state.selected >= first + count { state.selected -= count }
    var remaining: [Int: Navigation] = [:]
    for (index, entry) in state.navigations where index < first || index >= first + count {
     remaining[index < first ? index : index - count] = entry
    }
    state.navigations = remaining; tabs[tab] = state
   case 12:
    try payload.requireSize(8)
    let tab = try identity(payload.int()), pinned = try payload.byte()
    guard pinned <= 1 else { throw SessionImportFailure.invalid }
    tabs[tab, default: Tab()].pinned = pinned == 1
   case 16, 17:
    try payload.requireSize(16)
    let id = try identity(payload.int())
    if command == 16 { tabs.removeValue(forKey: id) }
    else { windows.removeValue(forKey: id); closedWindows.insert(id) }
   case 19 where includeStorageBindings:
    let size = try payload.int()
    guard size == payload.data.count - 4 else { throw SessionImportFailure.invalid }
    let tab = try identity(payload.int()), namespace = try payload.string()
    guard payload.finished, validStorageNamespace(namespace) else { throw SessionImportFailure.invalid }
    tabs[tab, default: Tab()].storageNamespace = namespace
   case 20:
    try payload.requireSize(4); activeWindow = try identity(payload.int())
   case 255:
    try payload.requireSize(0); marker = true
   default:
    guard standardMetadata.contains(command) || (version == 102 && yandexMetadata.contains(command)) else { throw SessionImportFailure.unsupportedCommand(command) }
    ignored[command, default: 0] += 1
   }
  }
  guard marker else { throw SessionImportFailure.invalid }
  let sourceWindows = Set(tabs.values.compactMap(\.window)).filter { !closedWindows.contains($0) && windows[$0, default: Window()].type == 0 }
  let windowOrder = sourceWindows.sorted { a, b in
   if (a == activeWindow) != (b == activeWindow) { return a == activeWindow }; return a < b
  }
  let prefix = "session-import-" + SHA256.hash(data: Data(sourceID.utf8)).map { String(format: "%02x", $0) }.joined() + "-"
  var result: [ImportedSessionTab] = [], selected: String?, skipped = 0, includedWindows = Set<Int>()
  for window in windowOrder {
   let ordered = tabs.filter { $0.value.window == window }.sorted {
    $0.value.position == $1.value.position ? $0.key < $1.key : $0.value.position < $1.value.position
   }
   var windowTabs: [(position: Int, id: String)] = []
   for (id, tab) in ordered {
    let indices = tab.navigations.keys.sorted()
    // Chromium selects the first entry at/after the requested index, clamped
    // to the last entry when its sparse navigation indices have a gap.
    guard let current = indices.firstIndex(where: { $0 >= tab.selected }) ?? indices.indices.last else { skipped += 1; continue }
    let index = indices[current]
    guard let entry = tab.navigations[index], let url = transferableURL(entry.url) else { skipped += 1; continue }
    let importedID = prefix + String(id)
    let title = entry.title.isEmpty ? (url == "taiga://newtab" ? "Новая вкладка" : URL(string: url)?.host ?? "Вкладка") : entry.title
    let trail = NavigationTrail(entries: indices.map { tab.navigations[$0]?.portableEntry }, selected: current)
    result.append(.init(id: importedID, sourceTabID: id, sourceWindowID: window, url: url, title: title, pinned: tab.pinned, navigationTrail: trail))
    windowTabs.append((tab.position, importedID)); includedWindows.insert(window)
   }
   if selected == nil { selected = windowTabs.first(where: { $0.position == windows[window, default: Window()].selected })?.id ?? windowTabs.first?.id }
  }
  guard !result.isEmpty else { throw SessionImportFailure.noTabs }
  let bindings = includeStorageBindings ? Dictionary(uniqueKeysWithValues: result.compactMap { tab in
   tabs[tab.sourceTabID]?.storageNamespace.map { (tab.id, $0) }
  }) : [:]
  return .init(tabs: result, selectedID: selected, windowCount: includedWindows.count, skippedTabs: skipped, ignoredCommands: ignored, sessionStorageBindings: bindings)
 }

 private struct ClosedTab {
  let id: Int
  let window: Int?
  let selected: Int
  let timestamp: Int64
  let ordinal: Int
  var pinned = false
  var navigations: [Navigation] = []
 }

 static func parseClosed(_ data: Data, sourceID: String) throws -> ImportedBrowserSession {
  var (reader, version) = try openSession(data, sourceID: sourceID)
  var records: [Int: ClosedTab] = [:]
  var members: [Int: [Int]] = [:]
  var window: (id: Int, remaining: Int, timestamp: Int64)?
  var tab: ClosedTab?
  var count = 0, marker = false, ignored: [Int: Int] = [:]
  let metadata: Set<Int> = [6, 7, 8, 10, 11, 12, 14, 16]
  let yandexMetadata: Set<Int> = [100, 102, 113, 114]

  func finishTab() {
   if let tab { records[tab.id] = tab }
   tab = nil
  }
  func removeEntry(_ id: Int) {
   records.removeValue(forKey: id)
   for child in members.removeValue(forKey: id) ?? [] where records[child]?.window == id {
    records.removeValue(forKey: child)
   }
  }
  while !reader.finished {
   try Task.checkCancellation()
   count += 1
   guard count <= 200_000 else { throw SessionImportFailure.tooLarge }
   let size = try reader.short()
   guard size >= 1 else { throw SessionImportFailure.invalid }
   let command = Int(try reader.byte())
   var payload = SessionBytes(try reader.bytes(size - 1))
   switch command {
   case 2:
    finishTab()
    guard window == nil else { throw SessionImportFailure.invalid }
    try payload.requireSize(4)
    removeEntry(try identity(payload.int()))
   case 3, 9:
    finishTab()
    guard window == nil else { throw SessionImportFailure.invalid }
    if command == 9 {
     guard try payload.int() == payload.data.count - 4 else { throw SessionImportFailure.invalid }
    } else if ![12, 24].contains(payload.data.count) { throw SessionImportFailure.invalid }
    let id = try identity(payload.int())
    _ = try payload.int() // Selected position in the window.
    let remaining = try payload.int()
    guard (1...200_000).contains(remaining) else { throw SessionImportFailure.invalid }
    let timestamp: Int64
    if command == 9 {
     timestamp = try payload.int64()
     _ = try payload.bytes(20) // Window bounds and show state.
     try payload.skipBlock(unit: 1) // Workspace.
     if !payload.finished { _ = try payload.int() } // Window type.
    } else {
     if !payload.finished { _ = try payload.int() } // Alignment padding.
     timestamp = payload.finished ? 0 : try payload.int64()
    }
    guard payload.finished else { throw SessionImportFailure.invalid }
    removeEntry(id)
    window = (id, remaining, timestamp)
   case 4:
    finishTab()
    guard [8, 16].contains(payload.data.count) else { throw SessionImportFailure.invalid }
    let id = try identity(payload.int()), selected = try payload.int()
    let timestamp = payload.finished ? 0 : try payload.int64()
    guard selected >= 0 else { throw SessionImportFailure.invalid }
    // A closed window stores its timestamp on the window record.
    tab = ClosedTab(id: id, window: window?.id, selected: selected,
                    timestamp: timestamp == 0 ? window?.timestamp ?? 0 : timestamp, ordinal: count)
    if let parent = window {
     members[parent.id, default: []].append(id)
     window = parent.remaining == 1 ? nil : (parent.id, parent.remaining - 1, parent.timestamp)
    }
   case 1:
    let (id, _, navigation) = try readNavigation(&payload)
    guard tab?.id == id else { throw SessionImportFailure.invalid }
    tab?.navigations.append(navigation)
   case 5:
    try payload.requireSize(1)
    guard tab != nil, try payload.byte() == 1 else { throw SessionImportFailure.invalid }
    tab?.pinned = true
   case 255:
    try payload.requireSize(0)
    guard window == nil else { throw SessionImportFailure.invalid }
    marker = true
   default:
    guard metadata.contains(command) || (version == 102 && yandexMetadata.contains(command)) else {
     throw SessionImportFailure.unsupportedCommand(command)
    }
    ignored[command, default: 0] += 1
   }
  }
  finishTab()
  guard marker, window == nil else { throw SessionImportFailure.invalid }
  var result: [ImportedSessionTab] = [], windows = Set<Int>(), skipped = 0
  var occurrences: [String: Int] = [:]
  for item in records.values.sorted(by: { $0.ordinal < $1.ordinal }) {
   try Task.checkCancellation()
   let entries = item.navigations.map(\.portableEntry)
   guard entries.indices.contains(item.selected), let current = entries[item.selected] else {
    skipped += 1; continue
   }
   // The source assigns new numeric IDs when it rewrites its closed history.
   // Use the closure time and portable trail, retaining identical tabs by count.
   let backCount = entries[..<item.selected].compactMap { $0 }.count
   let identityFields = [sourceID, String(item.timestamp), current.url, String(backCount)] + entries.compactMap { $0?.url }
   let key = SHA256.hash(data: Data(identityFields.joined(separator: "\0").utf8))
    .map { String(format: "%02x", $0) }.joined()
   let occurrence = occurrences[key, default: 0]
   occurrences[key] = occurrence + 1
   let id = "closed-import-\(key)-\(occurrence)"
   let title = current.title.isEmpty ? URL(string: current.url)?.host ?? "Вкладка" : current.title
   let trail = NavigationTrail(entries: entries, selected: item.selected)
   result.append(.init(id: id, sourceTabID: item.id, sourceWindowID: item.window ?? 0,
                       url: current.url, title: title, pinned: item.pinned, navigationTrail: trail))
   if let window = item.window { windows.insert(window) }
  }
  return .init(tabs: result, selectedID: nil, windowCount: windows.count, skippedTabs: skipped, ignoredCommands: ignored)
 }

 private static func openSession(_ data: Data, sourceID: String) throws -> (SessionBytes, Int) {
  guard data.count <= maximumBytes else { throw SessionImportFailure.tooLarge }
  guard !sourceID.isEmpty else { throw SessionImportFailure.invalid }
  var reader = SessionBytes(data)
  guard try reader.bytes(4) == Data("SNSS".utf8) else { throw SessionImportFailure.invalid }
  let version = try reader.int()
  guard [3, 102].contains(version) else { throw SessionImportFailure.unsupportedVersion(version) }
  return (reader, version)
 }
 private static func identity(_ value: Int) throws -> Int {
  guard value > 0 else { throw SessionImportFailure.invalid }
  return value
 }
 private static func readNavigation(_ payload: inout SessionBytes) throws -> (Int, Int, Navigation) {
  guard try payload.int() == payload.data.count - 4 else { throw SessionImportFailure.invalid }
  let tab = try identity(payload.int()), index = try payload.int()
  guard index >= 0 else { throw SessionImportFailure.invalid }
  let url = try payload.string(), title = try payload.string16()
  // Page state can contain forms and POST data. Only the address, title and
  // method flag are kept. A missing or unknown type mask is not a proven GET.
  try payload.skipBlock(unit: 1)
  _ = try payload.int() // Page transition.
  let typeMask = try? payload.int()
  return (tab, index, .init(url: url, title: title, portable: typeMask == 0))
 }

 private static func validStorageNamespace(_ value: String) -> Bool {
  let bytes = Array(value.utf8)
  guard bytes.count == 36 else { return false }
  return bytes.enumerated().allSatisfy { index, byte in
   if [8, 13, 18, 23].contains(index) { return byte == 45 || byte == 95 }
   return (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
  }
 }

 private static func transferableURL(_ text: String) -> String? {
  guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
  if ["http", "https"].contains(scheme) { return url.host?.isEmpty == false ? text : nil }
  if scheme == "file", url.host == nil || url.host == "" || url.host == "localhost" { return text }
  if scheme == "about", url.path == "blank" { return text }
  if scheme == "chrome", ["newtab", "ntp"].contains(url.host?.lowercased() ?? ""), ["", "/"].contains(url.path), url.query == nil, url.fragment == nil { return "taiga://newtab" }
  return nil
 }
}

private struct SessionBytes {
 let data: Data
 private(set) var offset = 0
 init(_ data: Data) { self.data = data }
 var finished: Bool { offset == data.count }
 func requireSize(_ count: Int) throws { guard data.count == count else { throw SessionImportFailure.invalid } }
 mutating func bytes(_ count: Int) throws -> Data {
  guard count >= 0, count <= data.count - offset else { throw SessionImportFailure.invalid }
  defer { offset += count }; return data.subdata(in: offset..<(offset + count))
 }
 mutating func byte() throws -> UInt8 {
  guard offset < data.count else { throw SessionImportFailure.invalid }
  defer { offset += 1 }; return data[offset]
 }
 mutating func short() throws -> Int { let low = try byte(), high = try byte(); return Int(low) | (Int(high) << 8) }
 mutating func int() throws -> Int {
  guard data.count - offset >= 4 else { throw SessionImportFailure.invalid }
  defer { offset += 4 }
  return data.withUnsafeBytes { Int(Int32(bitPattern: UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))) }
 }
 mutating func int64() throws -> Int64 {
  guard data.count - offset >= 8 else { throw SessionImportFailure.invalid }
  defer { offset += 8 }
  return data.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int64.self)) }
 }
 mutating func blockRange(unit: Int) throws -> Range<Int> {
  let length = try int()
  guard length >= 0, length <= (data.count - offset) / unit else { throw SessionImportFailure.invalid }
  let count = length * unit, padded = (count + 3) / 4 * 4
  guard padded <= data.count - offset else { throw SessionImportFailure.invalid }
  defer { offset += padded }; return offset..<(offset + count)
 }
 mutating func skipBlock(unit: Int) throws { _ = try blockRange(unit: unit) }
 mutating func string() throws -> String {
  let range = try blockRange(unit: 1)
  guard let value = String(data: data.subdata(in: range), encoding: .utf8) else { throw SessionImportFailure.invalid }; return value
 }
 mutating func string16() throws -> String {
  let range = try blockRange(unit: 2)
  guard let value = String(data: data.subdata(in: range), encoding: .utf16LittleEndian) else { throw SessionImportFailure.invalid }; return value
 }
}
