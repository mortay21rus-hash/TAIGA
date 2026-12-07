import Foundation
import CoreFoundation

struct SiteZoomEntry: Codable, Equatable, Identifiable, Sendable {
 let host: String
 let level: Double
 var id: String { host }
 var percent: Int { Self.percent(for: level) }

 static func percent(for level: Double) -> Int { Int((pow(1.2, level) * 100).rounded()) }

 static func validHost(_ host: String) -> Bool {
  guard !host.isEmpty, host.utf8.count <= 253,
        host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || [45, 46, 58, 91, 93].contains($0) }),
        let url = URLComponents(string: "https://" + host + "/") else { return false }
  return url.host == host && url.path == "/" && url.port == nil
 }
 static func validLevel(_ level: Double) -> Bool {
  let factor = pow(1.2, level)
  return level.isFinite && (0.25...5).contains(factor)
 }
 static func equal(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) <= 0.001 }
}

struct SiteZoomState: Codable, Equatable, Sendable {
 // Preset factors used by the browser's page zoom commands.
 static let presets = [25: 0.25, 33: 1.0 / 3, 50: 0.5, 67: 2.0 / 3, 75: 0.75,
                       80: 0.8, 90: 0.9, 100: 1, 110: 1.1, 125: 1.25, 150: 1.5,
                       175: 1.75, 200: 2, 250: 2.5, 300: 3, 400: 4, 500: 5]
 let defaultLevel: Double
 let entries: [SiteZoomEntry]
 var defaultPercent: Int { SiteZoomEntry.percent(for: defaultLevel) }
}
struct SiteZoomSnapshot: Equatable, Sendable {
 let entries: [SiteZoomEntry]
 let skipped: Int
}

enum SiteZoomImportFailure: LocalizedError {
 case invalid, tooLarge, empty
 var errorDescription: String? {
  switch self {
  case .invalid: "Не удалось прочитать настройки масштаба в этом файле."
  case .tooLarge: "Файл настроек слишком большой или содержит больше 256 масштабов сайтов."
  case .empty: "В файле нет сохранённых масштабов сайтов для переноса."
  }
 }
}

enum SiteZoomImport {
 static let maximumBytes = 16 * 1024 * 1024
 static func parse(_ data: Data) throws -> SiteZoomSnapshot {
  guard data.count <= maximumBytes else { throw SiteZoomImportFailure.tooLarge }
  guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw SiteZoomImportFailure.invalid }
  guard let partition = root["partition"] else { throw SiteZoomImportFailure.empty }
  guard let container = partition as? [String: Any] else { throw SiteZoomImportFailure.invalid }
  guard let stored = container["per_host_zoom_levels"] else { throw SiteZoomImportFailure.empty }
  guard let partitions = stored as? [String: Any] else { throw SiteZoomImportFailure.invalid }
  // The default storage partition has an empty relative path, so its
  // preference key is "x" with no encoded path suffix.
  guard let regular = partitions["x"] else { throw SiteZoomImportFailure.empty }
  guard let hosts = regular as? [String: Any] else { throw SiteZoomImportFailure.invalid }
  guard hosts.count <= 256 else { throw SiteZoomImportFailure.tooLarge }
  let entries: [SiteZoomEntry] = hosts.keys.sorted().compactMap { host in
   let raw = hosts[host]
   let value = (raw as? [String: Any])?["zoom_level"] ?? raw
   guard SiteZoomEntry.validHost(host), let number = value as? NSNumber,
         CFGetTypeID(number) != CFBooleanGetTypeID(),
         SiteZoomEntry.validLevel(number.doubleValue) else { return nil }
   return .init(host: host, level: number.doubleValue)
  }
  guard !entries.isEmpty else { throw SiteZoomImportFailure.empty }
  return .init(entries: entries, skipped: hosts.count - entries.count)
 }
}

struct SiteZoomPlan: Sendable {
 enum Decision: String, Sendable { case add, existing, sameDefault }
 struct Row: Identifiable, Sendable {
  let entry: SiteZoomEntry
  let decision: Decision
  var id: String { entry.host }
 }
 let rows: [Row]
 let defaultLevel: Double
 let skipped: Int
 var additions: [SiteZoomEntry] { rows.filter { $0.decision == .add }.map(\.entry) }
 var existingCount: Int { rows.filter { $0.decision == .existing }.count }
 var defaultCount: Int { rows.filter { $0.decision == .sameDefault }.count }
 init(snapshot: SiteZoomSnapshot, current: SiteZoomState) {
  defaultLevel = current.defaultLevel
  skipped = snapshot.skipped
  let existing = Set(current.entries.map(\.host))
  rows = snapshot.entries.map { entry in
   if existing.contains(entry.host) { return Row(entry: entry, decision: .existing) }
   if SiteZoomEntry.equal(entry.level, current.defaultLevel) { return Row(entry: entry, decision: .sameDefault) }
   return Row(entry: entry, decision: .add)
  }
 }
}
