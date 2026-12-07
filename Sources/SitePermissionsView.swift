import SwiftUI

struct SitePermissionsSnapshot: Decodable, Sendable {
 let origin: String
 let values: [String: SiteDefaultValue]
 let defaults: [String: SiteDefaultValue]
 var controlRow: [String: Any] { ["origin": origin, "values": values.mapValues(\.rawValue), "defaults": defaults.mapValues(\.rawValue)] }
}

extension BrowserModel {
 func sitePermissions(_ instance: BrowserInstance, key: SiteDefaultKey? = nil, value: SiteDefaultValue? = nil, origin: String? = nil) throws -> SitePermissionsSnapshot {
  guard liveInstances.contains(instance), !isTransitioning, !closing else { throw BrowserFailure(message: "Страница недоступна") }
  if let key {
   guard let value, let origin, !origin.isEmpty, value != .ask || key.permission,
    TAEngineSetSitePermission(instance.id, instance.generation, origin, key.rawValue, value.rawValue) else {
    throw BrowserFailure(message: "Не удалось изменить разрешение. Обнови панель: адрес сайта или действующее правило могло измениться.")
   }
  } else if value != nil || origin != nil { throw BrowserFailure(message: "Выбери разрешение сайта") }
  guard let pointer = TAEngineCopySitePermissions(instance.id, instance.generation) else { throw BrowserFailure(message: "Разрешения доступны на страницах сайтов http и https") }
  defer { free(pointer) }
  return try JSONDecoder().decode(SitePermissionsSnapshot.self, from: Data(String(cString: pointer).utf8))
 }
 func sitePermissionsCommand(_ arguments: [String: Any]) async throws -> Any {
  let operation = arguments["operation"] as? String ?? "status"
  guard arguments["operation"] == nil || arguments["operation"] is String, ["status", "update"].contains(operation),
   Set(arguments.keys).isSubset(of: ["action", "operation", "requiredBundle", "tab", "key", "value", "origin"]),
   arguments["tab"] == nil || arguments["tab"] is String else { throw BrowserFailure(message: "Неверная команда разрешений сайта") }
  let id = arguments["tab"] as? String ?? selected, owner = profile, generation = engineControlGeneration
  try await preparePageForControl(id)
  guard profile == owner, engineControlGeneration == generation, let instance = liveInstances.first(where: { $0.id == id }) else { throw CancellationError() }
  if operation == "update" {
   guard let text = arguments["key"] as? String, let key = SiteDefaultKey(rawValue: text),
    let raw = arguments["value"] as? String, let value = SiteDefaultValue(rawValue: raw), let origin = arguments["origin"] as? String else { throw BrowserFailure(message: "Нужны origin, key и value из текущей панели разрешений") }
   return try sitePermissions(instance, key: key, value: value, origin: origin).controlRow
  }
  guard arguments["key"] == nil, arguments["value"] == nil, arguments["origin"] == nil else { throw BrowserFailure(message: "Изменение разрешения требует update") }
  return try sitePermissions(instance).controlRow
 }
}

@MainActor struct SitePermissionsControls: View {
 @Bindable var model: BrowserModel
 @State private var snapshot: SitePermissionsSnapshot?
 @State private var owner: BrowserInstance?
 @State private var error = ""
 private let keys: [SiteDefaultKey] = [.camera, .microphone, .notifications, .sound, .popups]
 private func refresh() {
  guard let instance = model.current?.instance else { return }
  do { snapshot = try model.sitePermissions(instance); owner = instance; error = "" }
  catch { self.error = error.localizedDescription }
 }
 private func set(_ key: SiteDefaultKey, _ value: SiteDefaultValue) {
  guard let owner, model.current?.instance == owner, let snapshot else { return }
  do { self.snapshot = try model.sitePermissions(owner, key: key, value: value, origin: snapshot.origin); error = "" }
  catch { self.error = error.localizedDescription }
 }
 var body: some View {
  Group {
   if let snapshot {
    ForEach(keys) { key in
     if let value = snapshot.values[key.rawValue] {
      Picker(key.title, selection: Binding(get: { value }, set: { set(key, $0) })) {
       Text("Разрешить").tag(SiteDefaultValue.allow)
       if key.permission { Text("Спрашивать").tag(SiteDefaultValue.ask) }
       Text("Блокировать").tag(SiteDefaultValue.block)
       Text("Как в настройках").tag(SiteDefaultValue.default)
      }
     }
    }
    Text("Показаны действующие правила этого сайта. «Как в настройках» возвращает обычное правило TAIGA. Для открытой страницы может потребоваться перезагрузка.").font(.caption).foregroundStyle(.secondary)
   }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary); Button("Обновить разрешения") { refresh() } }
  }.task(id: model.pageInformationIdentity) { snapshot = nil; owner = nil; refresh() }
 }
}
