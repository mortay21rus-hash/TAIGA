import Foundation

struct BrowserHistoryRemoval: Codable, Equatable, Sendable {
 let url: String
 let timestamps: [Double]
}
struct BrowserHistoryEntry: Decodable, Equatable, Identifiable, Sendable {
 let url: String
 let title: String
 let lastVisitTime: Double?
 let dayLabel: String?
 let removals: [BrowserHistoryRemoval]
 var removalID = UUID().uuidString
 enum CodingKeys: String, CodingKey { case url, title, lastVisitTime, dayLabel, removals }
 var id: String { url + "\0" + (lastVisitTime.map { String($0) } ?? "") }
 var date: Date? { lastVisitTime.map { Date(timeIntervalSince1970: $0 / 1000) } }
 var displayDay: String { if let dayLabel, !dayLabel.isEmpty { return dayLabel }; return BrowserUI.string("Недавние посещения") }
 var controlRow: [String: Any] {
  var result: [String: Any] = ["url": url, "title": title, "removalID": removalID]
  if let lastVisitTime { result["lastVisitTime"] = lastVisitTime }
  return result
 }
}

@MainActor final class BrowserHistorySearch {
 private weak var model: BrowserModel?
 private let source = Bundle.main.url(forResource: "history-service", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
 private var busy = false
 private var waiters: [CheckedContinuation<Void, Never>] = []
 private var cacheScope: BrowserInstance?
 private var cached: [String: BrowserHistoryEntry] = [:]
 private var cacheOrder: [String] = []
 init(model: BrowserModel) { self.model = model }
 private func acquire() async {
  if busy { await withCheckedContinuation { waiters.append($0) } }
  else { busy = true }
 }
 private func release() {
  if waiters.isEmpty { busy = false }
  else { waiters.removeFirst().resume() }
 }
 func search(_ query: String, limit: Int = 8, since: Date? = nil) async throws -> [BrowserHistoryEntry] {
  guard !AppConfiguration.isPrivate else { return [] }
  guard let model else { throw BrowserFailure(message: "История пока недоступна") }
  let scope = BrowserInstance(id: model.engineControlID, generation: model.engineControlGeneration)
  guard query.utf8.count <= 4096, (1...200).contains(limit), since?.timeIntervalSince1970.isFinite != false else { throw BrowserFailure(message: "Некорректный запрос истории") }
  var config: [String: Any] = ["operation": "search", "query": query, "limit": limit]
  if let since { config["since"] = since.timeIntervalSince1970 * 1000 }
  let value = try await perform(config)
  guard scope == BrowserInstance(id: model.engineControlID, generation: model.engineControlGeneration), !model.isTransitioning, !model.closing else { throw CancellationError() }
  let entries = try JSONDecoder().decode([BrowserHistoryEntry].self, from: JSONSerialization.data(withJSONObject: value)).filter { BrowserAddress.external($0.url) != nil }
  do {
   if cacheScope != scope { cached.removeAll(); cacheOrder.removeAll(); cacheScope = scope }
   for entry in entries { cached[entry.removalID] = entry; cacheOrder.append(entry.removalID) }
   while cacheOrder.count > 1000 { cached.removeValue(forKey: cacheOrder.removeFirst()) }
  }
  return entries
 }
 func remove(_ removalID: String) async throws {
  guard !AppConfiguration.isPrivate, let model,
        cacheScope == BrowserInstance(id: model.engineControlID, generation: model.engineControlGeneration),
        let entry = cached[removalID] else { throw BrowserFailure(message: "Обнови список истории и выбери запись ещё раз") }
  guard !entry.removals.isEmpty, entry.removals.count <= 200,
        entry.removals.reduce(0, { $0 + $1.timestamps.count }) <= 20_000,
        entry.removals.allSatisfy({ BrowserAddress.external($0.url) != nil && !$0.timestamps.isEmpty && $0.timestamps.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 253_402_300_799_999 } }) else { throw BrowserFailure(message: "Открой полную историю для удаления этой записи") }
  let items = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry.removals))
  let scope = cacheScope
  guard let result = try await perform(["operation": "remove", "items": items]) as? [String: Any], result["removed"] as? Bool == true else { throw BrowserFailure(message: "Не удалось подтвердить удаление") }
  guard scope == BrowserInstance(id: model.engineControlID, generation: model.engineControlGeneration), !model.isTransitioning, !model.closing else { throw CancellationError() }
  let removed = Set(cached.values.filter { $0.id == entry.id }.map(\.removalID))
  for id in removed { cached.removeValue(forKey: id) }
  cacheOrder.removeAll { removed.contains($0) }
 }
 private func perform(_ configuration: [String: Any]) async throws -> Any {
  guard let model, model.engineControlLive, model.extensionsReady, let source else { throw BrowserFailure(message: "История пока недоступна") }
  let profile = model.profile, generation = model.engineControlGeneration, root = model.engineControlID
  func validate() throws {
   try Task.checkCancellation()
   guard model.profile == profile, model.engineControlGeneration == generation,
         model.engineControlLive, !model.isTransitioning, !model.closing else { throw CancellationError() }
  }
  await acquire(); defer { release() }
  try validate()
  let ready = "location.protocol === 'chrome:' && location.hostname === 'history' && document.readyState === 'complete' && Boolean(document.querySelector('history-app'))"
  if (try? await model.evaluate(ready, tab: root) as? Bool) != true {
   _ = try await model.devtools(root, "Page.navigate", ["url": "chrome://history/"])
   var loaded = false
   for _ in 0..<60 {
    try validate()
    if (try? await model.evaluate(ready, tab: root) as? Bool) == true { loaded = true; break }
    try await Task.sleep(for: .milliseconds(50))
   }
   guard loaded else { throw BrowserFailure(message: "История не успела открыться") }
  }
  try validate()
  let config = String(decoding: try JSONSerialization.data(withJSONObject: configuration), as: UTF8.self)
  let value = try await model.evaluate("(\(source))(\(config))", tab: root)
  try validate()
  return value
 }
}
