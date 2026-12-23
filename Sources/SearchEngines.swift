import AppKit
import SwiftUI

extension Notification.Name { static let taigaSearchEnginesChanged = Notification.Name("taiga.searchEnginesChanged") }
struct NativeSearchEngine: Codable, Identifiable, Sendable {
 let id: Int
 let name: String
 let displayName: String
 let keyword: String
 let url: String
 let canBeDefault: Bool
 let canBeEdited: Bool
 let canBeRemoved: Bool
 let urlLocked: Bool
 let isManaged: Bool
 let `default`: Bool
 var signature: [String: String] { ["name": name, "keyword": keyword, "url": url] }
 static func normalizedKeyword(_ raw: String) -> String? {
  let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  guard !keyword.isEmpty, keyword.count <= 250, !keyword.contains(where: \.isWhitespace),
        keyword.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
  return keyword
 }
 func searchAddress(_ query: String) -> URL? {
  guard !query.isEmpty, let address = BrowserAddress.searchURL(template: url, query: query),
        address.user == nil, address.password == nil else { return nil }
  return address
 }
}
struct SiteSearchCatalog {
 let page: String?
 let readAt: ContinuousClock.Instant
 let byKeyword: [String: NativeSearchEngine]

 init(page: String?, engines: [NativeSearchEngine]) {
  self.page = page
  readAt = ContinuousClock().now
  byKeyword = Dictionary(engines.compactMap { engine -> (String, NativeSearchEngine)? in
   guard let key = NativeSearchEngine.normalizedKeyword(engine.keyword), engine.searchAddress("TAIGA") != nil else { return nil }
   return (key, engine)
  }, uniquingKeysWith: { first, _ in first })
 }

 func match(_ input: String) -> NativeSearchEngine? {
  guard let key = NativeSearchEngine.normalizedKeyword(input) else { return nil }
  if let engine = byKeyword[key] { return engine }
  let address = key.contains("://") ? key : "https://" + key
  guard let parts = URLComponents(string: address), ["http", "https"].contains(parts.scheme ?? ""),
        let host = parts.host, parts.path.isEmpty || parts.path == "/", parts.query == nil,
        parts.fragment == nil, parts.user == nil, parts.password == nil else { return nil }
  return byKeyword[host] ?? byKeyword[host.hasPrefix("www.") ? String(host.dropFirst(4)) : "www." + host]
 }
}
struct SearchEnginesSnapshot: Codable, Sendable { let scopeID: String; let engines: [NativeSearchEngine] }
struct SearchEnginesScope {
 let profile: String
 let generation: String
 let issued: Date
 let rows: [Int: NativeSearchEngine]
}

extension BrowserModel {
 func refreshSiteSearchCatalog() async {
  guard !AppConfiguration.isPrivate, engineControlLive, extensionsReady, !coreSettingsBusy else { return }
  if let catalog = siteSearchCatalog, catalog.page == current?.url,
     catalog.readAt.duration(to: ContinuousClock().now) < .seconds(30) { return }
  _ = try? await searchEnginesCommand(["operation": "list"])
 }
 func searchSite(_ engine: NativeSearchEngine, query: String) -> Bool {
  guard !AppConfiguration.isPrivate, !isTransitioning, !closing, let current,
        let saved = siteSearchCatalog?.match(engine.keyword), saved.id == engine.id,
        saved.signature == engine.signature, let target = saved.searchAddress(query) else { return false }
  navigate(target.absoluteString, tab: current)
  select(current.id)
  return true
 }
 func searchEnginesCommand(_ arguments: [String: Any]) async throws -> Any {
  guard Set(arguments.keys).isSubset(of: ["operation", "scopeID", "id", "name", "keyword", "url"]), arguments["operation"] == nil || arguments["operation"] is String else { throw BrowserFailure(message: "Неверная команда поисковых систем") }
  let operation = arguments["operation"] as? String ?? "list"
  guard ["list", "add", "edit", "default", "remove"].contains(operation), !AppConfiguration.isPrivate,
   engineControlLive, extensionsReady, !isTransitioning, !closing else { throw BrowserFailure(message: "Настройки поиска доступны в обычном окне после запуска профиля") }
  guard !coreSettingsBusy, coreSettingsWorker == nil else { throw BrowserFailure(message: "Дождись завершения предыдущего изменения настроек") }
  let owner = profile, generation = engineControlGeneration
  let page = current?.url
  func valid() -> Bool { owner == profile && generation == engineControlGeneration && !isTransitioning && !closing }
  var command: [String: Any] = ["operation": operation]
  if ["edit", "default", "remove"].contains(operation) {
   guard let token = arguments["scopeID"] as? String, let saved = searchEngineScopes[token], saved.profile == owner, saved.generation == generation,
    Date().timeIntervalSince(saved.issued) < 300, let number = arguments["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let id = Int(exactly: number.doubleValue),
    let row = saved.rows[id] else { throw BrowserFailure(message: "Список поисковых систем устарел. Обнови его перед изменением.") }
   command["id"] = id; command["expected"] = row.signature
  } else if arguments["scopeID"] != nil || arguments["id"] != nil { throw BrowserFailure(message: "Лишние параметры списка или добавления поиска") }
  if operation == "add" || operation == "edit" {
   guard let raw = arguments["name"] as? String, let url = arguments["url"] as? String else { throw BrowserFailure(message: "Укажи название и адрес поиска") }
   let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
   guard !name.isEmpty, name.count <= 200, url.utf8.count <= 4096,
    let resolved = BrowserAddress.searchURL(template: url, query: "TAIGA"), let parts = URLComponents(url: resolved, resolvingAgainstBaseURL: false),
    parts.user == nil, parts.password == nil else { throw BrowserFailure(message: "Нужен адрес http или https с %s вместо запроса, без логина и пароля в адресе") }
   command["name"] = name; command["url"] = url
   if let value = arguments["keyword"] {
    guard let text = value as? String, let keyword = NativeSearchEngine.normalizedKeyword(text) else { throw BrowserFailure(message: "Введите ключевое слово без пробелов") }
    command["keyword"] = keyword
   }
  } else if arguments["name"] != nil || arguments["keyword"] != nil || arguments["url"] != nil { throw BrowserFailure(message: "Название, ключевое слово и адрес используются при добавлении или изменении") }
  guard let resource = Bundle.main.url(forResource: "search-engines", withExtension: "js") else {
   throw BrowserFailure(message: "Не удалось открыть настройки поиска")
  }
  let script = try String(contentsOf: resource, encoding: .utf8)
  let json = String(decoding: try JSONSerialization.data(withJSONObject: command), as: UTF8.self)
  let result = try await evaluateCoreSettings(.searchEngines, expression: "(\(script))(\(json))")
  guard valid(), !Task.isCancelled else { throw CancellationError() }
  guard let rows = result as? [[String: Any]], rows.count <= 2000 else { throw BrowserFailure(message: "Не удалось прочитать список поисковых систем") }
  let engines = try JSONDecoder().decode([NativeSearchEngine].self, from: JSONSerialization.data(withJSONObject: rows))
  siteSearchCatalog = SiteSearchCatalog(page: page, engines: engines)
  searchEngineScopes = searchEngineScopes.filter { $0.value.profile == owner && $0.value.generation == generation && Date().timeIntervalSince($0.value.issued) < 300 }
  if searchEngineScopes.count >= 32 { searchEngineScopes.removeAll() }
  let token = UUID().uuidString
  searchEngineScopes[token] = SearchEnginesScope(profile: owner, generation: generation, issued: Date(), rows: Dictionary(uniqueKeysWithValues: engines.map { ($0.id, $0) }))
  if operation != "list" { NotificationCenter.default.post(name: .taigaSearchEnginesChanged, object: nil) }
  return try JSONSerialization.jsonObject(with: JSONEncoder().encode(SearchEnginesSnapshot(scopeID: token, engines: engines)))
 }
}

private struct SearchEngineEdit: Identifiable {
 let id = UUID()
 let profile: String
 let scopeID: String?
 let engine: NativeSearchEngine?
 var name: String
 var keyword: String
 var url: String
}
private struct SearchEngineRemoval {
 let engine: NativeSearchEngine
 let scopeID: String
}
@MainActor struct NativeSearchEnginesView: View {
 @Bindable var model: BrowserModel
 @State private var snapshot: SearchEnginesSnapshot?
 @State private var editor: SearchEngineEdit?
 @State private var removing: SearchEngineRemoval?
 @State private var error = ""
 private var visible: [NativeSearchEngine] {
  (snapshot?.engines ?? []).filter { BrowserAddress.searchURL(template: $0.url, query: "TAIGA") != nil }
   .sorted { $0.default != $1.default ? $0.default : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
 }
 private func run(_ fields: [String: Any]) async -> Bool {
  let owner = model.profile
  do {
   let value = try await model.searchEnginesCommand(fields)
   guard !Task.isCancelled, model.profile == owner else { return false }
   snapshot = try JSONDecoder().decode(SearchEnginesSnapshot.self, from: JSONSerialization.data(withJSONObject: value)); error = ""; return true
  } catch is CancellationError { return false }
  catch { if model.profile == owner { self.error = error.localizedDescription }; return false }
 }
 private func command(_ operation: String, row: NativeSearchEngine, scope: String?) {
  guard let scope else { return }
  Task { _ = await run(["operation": operation, "scopeID": scope, "id": row.id]) }
 }
 private func save(_ edit: SearchEngineEdit) {
  guard model.profile == edit.profile else { editor = nil; return }
  var fields: [String: Any] = ["operation": edit.engine == nil ? "add" : "edit", "name": edit.name, "url": edit.url]
  if !edit.keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fields["keyword"] = edit.keyword }
  if let row = edit.engine, let scope = edit.scopeID { fields["scopeID"] = scope; fields["id"] = row.id }
  Task { if await run(fields) { editor = nil } }
 }
 var body: some View {
  Group {
   ForEach(visible) { row in
    let scope = snapshot?.scopeID
    HStack {
     VStack(alignment: .leading, spacing: 3) {
      HStack { Text(row.name); if row.default { Text("По умолчанию").font(.caption).foregroundStyle(.secondary) }; if row.isManaged { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) } }
      Text(row.keyword).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      Text(row.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
     }
     Spacer()
     SpringMenu { closeMenu in
      Button("Использовать по умолчанию") { closeMenu(); command("default", row: row, scope: scope) }.disabled(row.default || !row.canBeDefault)
      Button("Изменить…") { closeMenu(); error = ""; editor = SearchEngineEdit(profile: model.profile, scopeID: scope, engine: row, name: row.name, keyword: row.keyword, url: row.url) }.disabled(!row.canBeEdited)
      Button("Удалить…", role: .destructive) { closeMenu(); if let scope { removing = SearchEngineRemoval(engine: row, scopeID: scope) } }.disabled(!row.canBeRemoved || row.default)
     } label: { Image(systemName: "ellipsis") }.fixedSize().disabled(model.coreSettingsBusy)
    }
   }
   HStack { Button("Добавить поисковую систему…") { error = ""; editor = SearchEngineEdit(profile: model.profile, scopeID: nil, engine: nil, name: "", keyword: "", url: "") }; Button("Обновить список") { Task { _ = await run(["operation": "list"]) } }; if model.coreSettingsBusy { ProgressView().controlSize(.small) } }.disabled(model.coreSettingsBusy || !model.extensionsReady || AppConfiguration.isPrivate)
   Text("Для поиска по сайту введи его ключевое слово в адресную строку и нажми Tab. В адресе поиска %s заменяется запросом.").font(.caption).foregroundStyle(.secondary)
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary) }
  }.task(id: model.profile + String(model.extensionsReady)) { snapshot = nil; editor = nil; removing = nil; if model.extensionsReady && !AppConfiguration.isPrivate { _ = await run(["operation": "list"]) } }
   .springSheet(item: $editor) { edit in
    SearchEngineEditor(value: edit, busy: model.coreSettingsBusy, error: error, cancel: { editor = nil }, save: save)
   }
   .alert("Удалить поисковую систему?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
    Button("Отмена", role: .cancel) { removing = nil }
    Button("Удалить", role: .destructive) { command("remove", row: item.engine, scope: item.scopeID); removing = nil }
   } message: { item in Text(item.engine.name) }
 }
}
@MainActor private struct SearchEngineEditor: View {
 @State var value: SearchEngineEdit
 let busy: Bool
 let error: String
 let cancel: () -> Void
 let save: (SearchEngineEdit) -> Void
 var body: some View {
  VStack(alignment: .leading, spacing: 16) {
   PanelHeading(title: value.engine == nil ? "Добавить поиск" : "Изменить поиск", symbol: "magnifyingglass", color: .blue, compact: true)
   TextField("Название", text: $value.name).textFieldStyle(.roundedBorder)
   TextField("Ключевое слово", text: $value.keyword).textFieldStyle(.roundedBorder)
   TextField("Адрес поиска с %s вместо запроса", text: $value.url).textFieldStyle(.roundedBorder).disabled(value.engine?.urlLocked == true)
   Text("Например: https://example.com/search?q=%s").font(.caption).foregroundStyle(.secondary)
   if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
   HStack { Spacer(); Button("Отмена", action: cancel).keyboardShortcut(.cancelAction); Button("Сохранить") { save(value) }.keyboardShortcut(.defaultAction).disabled(value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || value.url.isEmpty) }
  }.padding(24).frame(width: 520).panelBackground().disabled(busy)
 }
}
