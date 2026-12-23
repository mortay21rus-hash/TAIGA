import Foundation
import SwiftUI

struct TabNavigationSnapshot: Codable, Sendable {
 struct Entry: Codable, Identifiable, Sendable {
  let id: Int
  let url: String
  let title: String
  var address: String {
   guard var parts = URLComponents(string: url) else { return "Страница" }
   parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
   return String((parts.string ?? "Страница").prefix(240))
  }
  var label: String { title.isEmpty ? address : String(title.prefix(200)) }
 }
 let currentIndex: Int
 let entries: [Entry]
}

extension BrowserModel {
 func tabNavigation(_ instance: BrowserInstance) async throws -> TabNavigationSnapshot {
  let owner = profile, generation = engineControlGeneration
  guard liveInstances.contains(instance), !isTransitioning, !closing else { throw CancellationError() }
  let result = try await devtools(instance.id, "Page.getNavigationHistory")
  guard profile == owner, engineControlGeneration == generation, liveInstances.contains(instance), !isTransitioning, !closing else { throw CancellationError() }
  let data = try JSONSerialization.data(withJSONObject: result)
  guard data.count <= 4_000_000 else { throw BrowserFailure(message: "Слишком большая история вкладки") }
  let value = try JSONDecoder().decode(TabNavigationSnapshot.self, from: data)
  guard value.entries.count <= 1000, value.entries.indices.contains(value.currentIndex), Set(value.entries.map(\.id)).count == value.entries.count else { throw BrowserFailure(message: "История вкладки пока не готова") }
  return value
 }
 func navigateHistory(_ instance: BrowserInstance, entryID: Int, requiringSelection: Bool = false) async throws {
  let value = try await tabNavigation(instance)
  guard !requiringSelection || current?.instance == instance else { throw CancellationError() }
  guard let entry = value.entries.first(where: { $0.id == entryID }), !entry.url.isEmpty else { throw BrowserFailure(message: "Эта запись истории уже недоступна") }
  _ = try await devtools(instance.id, "Page.navigateToHistoryEntry", ["entryId": entryID])
 }
 func showTabHistory() {
  guard canUsePageTools, nativeSheet == nil, coordinator?.hasAttachedSheet != true else { return }
  coordinator?.window.makeKeyAndOrderFront(nil)
  dismissLibrary(); tabHistoryPopoverOpen = true
 }
 func tabNavigationCommand(_ arguments: [String: Any]) async throws -> Any {
  guard arguments["operation"] == nil || arguments["operation"] is String,
   Set(arguments.keys).isSubset(of: ["action", "operation", "requiredBundle", "tab", "navigationID", "entryID"]) else { throw BrowserFailure(message: "Неверная команда истории вкладки") }
  let operation = arguments["operation"] as? String ?? "list"
  if operation == "hide" { tabHistoryPopoverOpen = false; return ["requested": true, "openRequested": false] }
  guard ["list", "go", "show"].contains(operation) else { throw BrowserFailure(message: "Неизвестное действие истории вкладки") }
  let owner = profile, generation = engineControlGeneration
  let id = arguments["tab"] as? String ?? selected
  guard arguments["tab"] == nil || arguments["tab"] is String else { throw BrowserFailure(message: "Нужен ID вкладки") }
  try await preparePageForControl(id)
  guard let instance = liveInstances.first(where: { $0.id == id }), profile == owner, engineControlGeneration == generation, !isTransitioning, !closing else { throw BrowserFailure(message: "Вкладка недоступна") }
  if operation == "show" {
   guard current?.instance == instance, canUsePageTools, nativeSheet == nil, coordinator?.hasAttachedSheet != true else { throw BrowserFailure(message: "Выбери вкладку и закрой открытый диалог") }
   showTabHistory(); return ["requested": true, "openRequested": true]
  }
  if operation == "go" {
   guard let token = arguments["navigationID"] as? String, let saved = navigationRequests[token], saved.0 == instance, saved.1 == profile, saved.2 == engineControlGeneration,
    let number = arguments["entryID"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let entryID = Int(exactly: number.doubleValue), saved.3.contains(entryID) else {
    throw BrowserFailure(message: "Список переходов устарел. Сначала прочитай историю этой вкладки.")
   }
   try await navigateHistory(instance, entryID: entryID)
   return ["requested": true, "entryID": entryID]
  }
  let value = try await tabNavigation(instance), token = UUID().uuidString
  guard profile == owner, engineControlGeneration == generation, liveInstances.contains(instance), !isTransitioning, !closing else { throw CancellationError() }
  if navigationRequests.count >= 32 { navigationRequests.removeAll() }
  navigationRequests[token] = (instance, profile, engineControlGeneration, Set(value.entries.map(\.id)))
  var result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
  result["navigationID"] = token; result["tab"] = instance.id
  return result
 }
}

@MainActor struct TabNavigationView: View {
 @Bindable var model: BrowserModel
 @State private var snapshot: TabNavigationSnapshot?
 @State private var owner: BrowserInstance?
 @State private var busy = false
 @State private var error = ""
 private func load() async {
  guard let instance = model.current?.instance else { return }
  busy = true; defer { busy = false }
  do {
   let value = try await model.tabNavigation(instance)
   guard !Task.isCancelled, model.current?.instance == instance else { return }
   owner = instance; snapshot = value; error = ""
  } catch is CancellationError { }
  catch { self.error = error.localizedDescription }
 }
 private func go(_ id: Int) {
  guard !busy, let owner, model.current?.instance == owner else { return }
  busy = true
  Task {
   defer { busy = false }
   do { try await model.navigateHistory(owner, entryID: id, requiringSelection: true); model.tabHistoryPopoverOpen = false }
   catch is CancellationError { }
   catch { self.error = error.localizedDescription }
  }
 }
 @ViewBuilder private func row(_ index: Int, in snapshot: TabNavigationSnapshot) -> some View {
  let item = snapshot.entries[index], current = index == snapshot.currentIndex
  Button { go(item.id) } label: {
   HStack(spacing: 10) {
    Image(systemName: current ? "circle.inset.filled" : "globe").foregroundStyle(current ? Color.accentColor : .secondary).frame(width: 20)
    VStack(alignment: .leading, spacing: 3) {
     Text(item.url.isEmpty ? BrowserUI.string("Недоступная страница") : item.label).lineLimit(1)
     if !item.url.isEmpty { Text(item.address).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
    }
    Spacer(minLength: 0)
   }.padding(.vertical, 4).contentShape(Rectangle())
  }.buttonStyle(.plain).disabled(current || busy || item.url.isEmpty)
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 10) {
   HStack { PanelHeading(title: "История этой вкладки", symbol: "clock.arrow.circlepath", color: .indigo, compact: true); Spacer(); if busy { ProgressView().controlSize(.small) } }.padding([.horizontal, .top], 16)
   if let snapshot {
    List {
     if snapshot.currentIndex > 0 { Section("Назад") { ForEach(Array((0..<snapshot.currentIndex).reversed()), id: \.self) { row($0, in: snapshot) } } }
     Section("Сейчас") { row(snapshot.currentIndex, in: snapshot) }
     if snapshot.currentIndex + 1 < snapshot.entries.count { Section("Вперёд") { ForEach(Array((snapshot.currentIndex + 1)..<snapshot.entries.count), id: \.self) { row($0, in: snapshot) } } }
    }.listStyle(.inset).scrollContentBackground(.hidden).panelSurface(radius: 16).padding(.horizontal, 10)
   }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16); Button("Повторить") { Task { await load() } }.padding(.horizontal, 16) }
   Spacer(minLength: 0)
  }.frame(width: 430, height: 390).padding(.bottom, 10).panelBackground().task(id: model.selected) { await load() }
 }
}
