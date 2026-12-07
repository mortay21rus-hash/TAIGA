import Foundation
import SwiftUI

struct SiteDataSnapshot: Codable, Sendable {
 struct Usage: Codable, Sendable { let storageType: String; let usage: Double }
 let scopeID: String
 let origin: String
 let usage: Double
 let quota: Double
 let usageBreakdown: [Usage]
 var formattedUsage: String { ByteCountFormatter.string(fromByteCount: Int64(min(max(0, usage), 9e18)), countStyle: .file) }
}
struct SiteDataReference {
 let instance: BrowserInstance
 let profile: String
 let generation: String
 let origin: String
 let issued: Date
}

extension BrowserModel {
 func siteDataStatus(_ instance: BrowserInstance) async throws -> SiteDataSnapshot {
  let owner = profile, generation = engineControlGeneration
  let origin = try sitePermissions(instance).origin
  let result = try await devtools(instance.id, "Storage.getUsageAndQuota", ["origin": origin], timeout: 10)
  guard owner == profile, generation == engineControlGeneration, liveInstances.contains(instance), !isTransitioning, !closing,
   try sitePermissions(instance).origin == origin else { throw CancellationError() }
  guard let usage = result["usage"] as? Double, let quota = result["quota"] as? Double,
   usage.isFinite, quota.isFinite, usage >= 0, quota >= 0 else { throw BrowserFailure(message: "Не удалось прочитать размер данных сайта") }
  let rows = result["usageBreakdown"] as? [[String: Any]] ?? []
  let breakdown = rows.prefix(100).compactMap { row -> SiteDataSnapshot.Usage? in
   guard let kind = row["storageType"] as? String, kind.count <= 80, let bytes = row["usage"] as? Double, bytes.isFinite, bytes >= 0 else { return nil }
   return .init(storageType: kind, usage: bytes)
  }
  siteDataReferences = siteDataReferences.filter { $0.value.profile == owner && $0.value.generation == generation && liveInstances.contains($0.value.instance) && Date().timeIntervalSince($0.value.issued) < 300 }
  if siteDataReferences.count >= 128, let oldest = siteDataReferences.min(by: { $0.value.issued < $1.value.issued })?.key { siteDataReferences.removeValue(forKey: oldest) }
  let token = UUID().uuidString
  siteDataReferences[token] = SiteDataReference(instance: instance, profile: owner, generation: generation, origin: origin, issued: Date())
  return SiteDataSnapshot(scopeID: token, origin: origin, usage: usage, quota: quota, usageBreakdown: breakdown)
 }
 func clearSiteData(_ token: String, tab: String, reload: Bool = false, requiringSelection: Bool = false) async throws -> String {
  guard let ref = siteDataReferences[token], ref.instance.id == tab, ref.profile == profile, ref.generation == engineControlGeneration,
   liveInstances.contains(ref.instance), Date().timeIntervalSince(ref.issued) < 300, !isTransitioning, !closing,
   !requiringSelection || current?.instance == ref.instance,
   try sitePermissions(ref.instance).origin == ref.origin else { throw BrowserFailure(message: "Сайт изменился или список данных устарел. Обнови сведения о странице.") }
  siteDataReferences.removeValue(forKey: token)
  _ = try await devtools(ref.instance.id, "Storage.clearDataForOrigin", ["origin": ref.origin, "storageTypes": "all"], timeout: 30)
  guard ref.profile == profile, ref.generation == engineControlGeneration, liveInstances.contains(ref.instance), !isTransitioning, !closing else { throw CancellationError() }
  if reload, try sitePermissions(ref.instance).origin == ref.origin, !requiringSelection || current?.instance == ref.instance { TAEngineAction(ref.instance.id, 2) }
  return ref.origin
 }
 func siteDataCommand(_ arguments: [String: Any]) async throws -> Any {
  guard Set(arguments.keys).isSubset(of: ["operation", "tab", "scopeID", "reload"]), arguments["operation"] == nil || arguments["operation"] is String,
   arguments["tab"] == nil || arguments["tab"] is String else { throw BrowserFailure(message: "Неверная команда данных сайта") }
  let operation = arguments["operation"] as? String ?? "status", id = arguments["tab"] as? String ?? selected
  if operation == "clear" {
   guard let token = arguments["scopeID"] as? String else { throw BrowserFailure(message: "Сначала прочитай данные выбранного сайта") }
   if let raw = arguments["reload"] {
    guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw BrowserFailure(message: "reload должен быть true или false") }
   }
   let origin = try await clearSiteData(token, tab: id, reload: arguments["reload"] as? Bool ?? false)
   return ["requested": true, "origin": origin]
  }
  guard operation == "status", arguments["scopeID"] == nil, arguments["reload"] == nil else { throw BrowserFailure(message: "Неизвестное действие данных сайта") }
  let owner = profile, generation = engineControlGeneration
  try await preparePageForControl(id)
  guard owner == profile, generation == engineControlGeneration, let instance = liveInstances.first(where: { $0.id == id }) else { throw CancellationError() }
  return try JSONSerialization.jsonObject(with: JSONEncoder().encode(try await siteDataStatus(instance)))
 }
}

@MainActor struct SiteDataControls: View {
 @Bindable var model: BrowserModel
 @State private var snapshot: SiteDataSnapshot?
 @State private var instance: BrowserInstance?
 @State private var error = ""
 @State private var busy = false
 @State private var confirming = false
 private func refresh() async {
  guard let owner = model.current?.instance else { return }
  do {
   let result = try await model.siteDataStatus(owner)
   guard !Task.isCancelled, model.current?.instance == owner else { return }
   instance = owner; snapshot = result; error = ""
  } catch is CancellationError { }
  catch { if !Task.isCancelled, model.current?.instance == owner { self.error = error.localizedDescription } }
 }
 private func clear() {
  guard !busy, let snapshot, let instance, model.current?.instance == instance else { return }
  busy = true
  Task {
   defer { busy = false }
   do {
    _ = try await model.clearSiteData(snapshot.scopeID, tab: instance.id, reload: true, requiringSelection: true)
    model.status = "Данные сайта удалены"
    await refresh()
   } catch is CancellationError { }
   catch { self.error = error.localizedDescription }
  }
 }
 var body: some View {
  Group {
   if let snapshot {
    LabeledContent("Хранилище сайта", value: snapshot.formattedUsage).font(.callout)
    Text("Cookie не включены в этот размер. Удаление данных может потребовать повторного входа в аккаунт.").font(.caption).foregroundStyle(.secondary)
    Button("Удалить данные этого сайта…", role: .destructive) { confirming = true }.disabled(busy)
   }
   if busy { ProgressView().controlSize(.small) }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary); Button("Обновить данные сайта") { Task { await refresh() } }.disabled(busy) }
  }.task(id: model.pageInformationIdentity) { snapshot = nil; instance = nil; confirming = false; await refresh() }
   .alert("Удалить данные сайта?", isPresented: $confirming) {
    Button("Отмена", role: .cancel) { }
    Button("Удалить данные", role: .destructive) { clear() }
   } message: { Text("\(snapshot?.origin ?? "")\nCookie и локальное хранилище будут удалены, а страница перезагружена. Возможно, потребуется снова войти в аккаунт.") }
 }
}
