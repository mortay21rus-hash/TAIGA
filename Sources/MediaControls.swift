import AppKit
import SwiftUI

struct BrowserMediaTranslation: Codable, Sendable {
 enum Phase: String, Codable, Sendable { case ready, processing, translated, failed, unknown }
 let phase: Phase
 let message: String
 let liveVoice: Bool?
}

struct BrowserMediaItem: Codable, Identifiable, Sendable {
 let id: String
 let tab: String
 let title: String
 let artist: String
 let paused: Bool
 let ended: Bool
 let currentTime: Double
 let duration: Double?
 let canSeek: Bool
 let volume: Double
 let muted: Bool
 let tabMuted: Bool
 let rate: Double
 let video: Bool
 let translationAvailable: Bool
 let translation: BrowserMediaTranslation?
}
struct BrowserMediaReference {
 let instance: BrowserInstance
 let profile: String
 let generation: String
 let navigationRevision: UUID?
 let context: Int
 let sessionID: String?
 let key: String
 var touched: Date
}

extension BrowserModel {
 private func mediaEvaluation(_ instance: BrowserInstance, context: Int, sessionID: String?, command: [String: Any], userGesture: Bool = false) async throws -> Any {
  guard let resource = Bundle.main.url(forResource: "media-controls", withExtension: "js") else { throw BrowserFailure(message: "Не найдены инструменты воспроизведения") }
  let json = String(decoding: try JSONSerialization.data(withJSONObject: command), as: UTF8.self)
  let script = try String(contentsOf: resource, encoding: .utf8)
  let translator: String
  if let operation = command["operation"] as? String, ["list", "mute"].contains(operation),
     let source = videoTranslationControlsScript { translator = "(\(source))()" }
  else { translator = "undefined" }
  let result = try await devtools(instance.id, "Runtime.evaluate", ["expression": "(\(script))(\(json), \(translator))", "contextId": context,
   "returnByValue": true, "awaitPromise": true, "userGesture": userGesture], sessionID: sessionID, timeout: 5)
  if let details = result["exceptionDetails"] as? [String: Any] {
   let reason = ((details["exception"] as? [String: Any])?["description"] as? String)?.components(separatedBy: .newlines).first ?? "Обнови панель."
   throw BrowserFailure(message: "Проигрыватель не выполнил действие: \(String(reason.prefix(400)))")
  }
  return (result["result"] as? [String: Any])?["value"] ?? NSNull()
 }
 private func mediaFrames(_ instance: BrowserInstance, tab: BrowserTab?, validate: () throws -> Void) async throws -> [(id: String, sessionID: String?)] {
  if let tab {
   let (main, documents) = try await frameDocuments(tab, includeNonWebDocuments: true, validate: validate)
   let root = documents.first { $0.frameID == main }.map { [$0] } ?? []
   return (root + documents.filter { $0.frameID != main }).prefix(32).map { ($0.frameID, $0.sessionID) }
  }
  // The separate assistant panel has a live instance without a tab model.
  let tree = try await devtools(instance.id, "Page.getFrameTree", timeout: 5)
  try validate()
  var frames: [(id: String, sessionID: String?)] = []
  func visit(_ node: [String: Any]) {
   guard frames.count < 32 else { return }
   if let frame = node["frame"] as? [String: Any], let id = frame["id"] as? String { frames.append((id, nil)) }
   for child in node["childFrames"] as? [[String: Any]] ?? [] { visit(child) }
  }
  if let root = tree["frameTree"] as? [String: Any] { visit(root) }
  return frames
 }
 func mediaItems() async throws -> [BrowserMediaItem] {
  let owner = profile, generation = engineControlGeneration
  func valid() -> Bool { profile == owner && engineControlGeneration == generation && !isTransitioning && !closing }
  guard valid() else { throw CancellationError() }
  mediaReferences = mediaReferences.filter { $0.value.profile == owner && $0.value.generation == generation && liveInstances.contains($0.value.instance) && Date().timeIntervalSince($0.value.touched) < 120 }
  let instances = liveInstances.filter { $0.id != engineControlID && $0 != coreSettingsWorker }
  var items: [BrowserMediaItem] = []
  for instance in instances.prefix(100) {
   guard valid(), !Task.isCancelled else { throw CancellationError() }
   let tab = tabs.first { $0.instance == instance } ?? miniAppPages.values.first { $0.instance == instance }
   if let tab, tab.isNewTab || tab.frozen || tab.retainedDiscarded || BrowserAddress.internalDisplayURL(tab.url) != nil { continue }
   let revision = tab?.navigationRevision
   func validate() throws {
    guard valid(), !Task.isCancelled else { throw CancellationError() }
    guard liveInstances.contains(instance), tab?.navigationRevision == revision else {
     throw BrowserFailure(message: "Страница изменилась во время чтения проигрывателей")
    }
   }
   do {
    for frame in try await mediaFrames(instance, tab: tab, validate: validate) {
     try validate()
     do {
      let world = try await devtools(instance.id, "Page.createIsolatedWorld", ["frameId": frame.id, "worldName": "TAIGA Media Controls"], sessionID: frame.sessionID, timeout: 5)
      try validate()
      guard let context = world["executionContextId"] as? Int else { continue }
      let rows = try await mediaEvaluation(instance, context: context, sessionID: frame.sessionID, command: ["operation": "list"]) as? [[String: Any]] ?? []
      try validate()
      for row in rows.prefix(64) {
       guard let key = row["key"] as? String, key.count <= 64, items.count < 256 else { continue }
       let existing = mediaReferences.first { _, ref in
        // Multiple inspector sessions can reach the same isolated script and element.
        ref.instance == instance && ref.profile == owner && ref.generation == generation && ref.key == key
       }?.key
       let token = existing ?? UUID().uuidString
       var payload = row; payload.removeValue(forKey: "key"); payload["id"] = token; payload["tab"] = instance.id
       payload["tabMuted"] = tab?.muted ?? false
       let item = try JSONDecoder().decode(BrowserMediaItem.self, from: JSONSerialization.data(withJSONObject: payload))
       mediaReferences[token] = BrowserMediaReference(instance: instance, profile: owner, generation: generation, navigationRevision: revision,
        context: context, sessionID: frame.sessionID, key: key, touched: Date())
       items.append(item)
      }
     } catch is CancellationError { throw CancellationError() }
     catch { continue }
    }
   } catch is CancellationError { throw CancellationError() }
   catch { continue }
  }
  guard valid(), !Task.isCancelled else { throw CancellationError() }
  if mediaReferences.count > 1024 {
   let retained = Set(items.map(\.id)); mediaReferences = mediaReferences.filter { retained.contains($0.key) }
  }
  return items.sorted { !$0.paused && $1.paused }
 }
 func mediaReference(_ token: String) throws -> BrowserMediaReference {
  guard let ref = mediaReferences[token], ref.profile == profile,
        ref.generation == engineControlGeneration, liveInstances.contains(ref.instance),
        Date().timeIntervalSince(ref.touched) < 120, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Список проигрывателей устарел. Обнови панель.")
  }
  let tab = tabs.first { $0.instance == ref.instance } ?? miniAppPages.values.first { $0.instance == ref.instance }
  guard tab?.navigationRevision == ref.navigationRevision else {
   throw BrowserFailure(message: "Страница проигрывателя изменилась. Обнови панель.")
  }
  return ref
 }
 func mediaCommand(_ arguments: [String: Any]) async throws -> Any {
  guard Set(arguments.keys).isSubset(of: ["operation", "mediaID", "value"]), arguments["operation"] == nil || arguments["operation"] is String else { throw BrowserFailure(message: "Неверная команда воспроизведения") }
  let operation = arguments["operation"] as? String ?? "list"
  if operation == "list" {
   guard arguments["mediaID"] == nil, arguments["value"] == nil else { throw BrowserFailure(message: "Лишние параметры списка проигрывателей") }
   return try JSONSerialization.jsonObject(with: JSONEncoder().encode(try await mediaItems()))
  }
  if operation == "show" || operation == "hide" {
   guard arguments.count == 1 else { throw BrowserFailure(message: "Лишние параметры панели воспроизведения") }
   if operation == "show" {
    guard !isTransitioning, !closing, nativeSheet == nil, coordinator?.hasAttachedSheet != true else { throw BrowserFailure(message: "Сначала закрой открытый диалог") }
    coordinator?.window.makeKeyAndOrderFront(nil)
   }
   mediaPopoverOpen = operation == "show"; return ["openRequested": mediaPopoverOpen]
  }
  guard ["play", "pause", "mute", "seek", "rate"].contains(operation), let token = arguments["mediaID"] as? String else {
   throw BrowserFailure(message: "Неизвестная команда или проигрыватель")
  }
  let ref = try mediaReference(token)
  var command: [String: Any] = ["operation": operation, "key": ref.key]
  if operation == "mute" {
   guard let value = arguments["value"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw BrowserFailure(message: "Нужно указать состояние звука") }
   command["value"] = value.boolValue
  } else if operation == "seek" || operation == "rate" {
   guard let value = arguments["value"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite,
    (operation == "seek" ? (-600...600).contains(value.doubleValue) : (0.25...4).contains(value.doubleValue)) else { throw BrowserFailure(message: "Некорректная перемотка или скорость") }
   command["value"] = value.doubleValue
  } else if arguments["value"] != nil { throw BrowserFailure(message: "Лишний параметр воспроизведения") }
  let result = try await mediaEvaluation(ref.instance, context: ref.context, sessionID: ref.sessionID, command: command, userGesture: true)
  guard ref.profile == profile, ref.generation == engineControlGeneration, liveInstances.contains(ref.instance), !isTransitioning, !closing else { throw CancellationError() }
  if operation == "mute", (command["value"] as? Bool) == false, let tab = tabs.first(where: { $0.instance == ref.instance }), tab.muted { toggleTabSound(tab.id) }
  return result
 }
}

@MainActor struct MediaControlsView: View {
 @Bindable var model: BrowserModel
 @State private var items: [BrowserMediaItem] = []
 @State private var busy = false
 @State private var error = ""
 private func refresh() async {
  do { let rows = try await model.mediaItems(); guard !Task.isCancelled else { return }; items = rows; error = "" }
  catch is CancellationError { }
  catch { self.error = error.localizedDescription }
 }
 private func perform(_ operation: String, item: BrowserMediaItem, value: Any? = nil) {
  guard !busy else { return }; busy = true
  Task {
   defer { busy = false }
   do {
    if ["start", "original", "menu"].contains(operation) {
     _ = try await model.videoTranslation(operation, mediaID: item.id)
     if operation == "menu" { model.mediaPopoverOpen = false }
     else { await refresh() }
     return
    }
    var fields: [String: Any] = ["operation": operation, "mediaID": item.id]; if let value { fields["value"] = value }
    _ = try await model.mediaCommand(fields); await refresh()
   } catch { self.error = error.localizedDescription }
  }
 }
 private func time(_ seconds: Double) -> String { let value = Int(min(max(0, seconds), 999_999_999)); return String(format: "%d:%02d", value / 60, value % 60) }
 var body: some View {
  VStack(spacing: 0) {
   HStack { PanelHeading(title: "Аудио и видео", symbol: "play.rectangle.fill", color: .pink, compact: true); Spacer(); Button { model.mediaPopoverOpen = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).accessibilityLabel("Закрыть панель воспроизведения") }.padding(16)
   Divider()
   ScrollView {
    LazyVStack(spacing: 12) {
     ForEach(items) { item in
      VStack(alignment: .leading, spacing: 9) {
       HStack {
        Image(systemName: item.video ? "video" : "music.note").foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 2) { Text(item.title.isEmpty ? "Воспроизведение" : item.title).font(.headline).lineLimit(2); if !item.artist.isEmpty { Text(item.artist).font(.caption).foregroundStyle(.secondary) } }
        Spacer()
        if model.tabs.contains(where: { $0.id == item.tab }) {
         if let translation = item.translation {
          if translation.phase == .translated {
           Button("Оригинал") { perform("original", item: item) }.controlSize(.small).disabled(busy)
          } else if translation.phase != .processing {
           Button("Перевести") { perform("start", item: item) }.controlSize(.small).disabled(busy)
          }
          Button { perform("menu", item: item) } label: { Image(systemName: "gearshape") }
           .buttonStyle(.borderless).help("Настройки перевода").accessibilityLabel("Настройки перевода").disabled(busy)
         }
         Button("К вкладке") { model.mediaPopoverOpen = false; model.select(item.tab) }.controlSize(.small)
        }
       }
       if let translation = item.translation {
        if translation.phase == .processing {
         Label("Готовится озвучка", systemImage: "hourglass").font(.caption).foregroundStyle(.secondary)
        } else if translation.phase == .translated {
         Text(translation.liveVoice == true ? "Живые голоса" : "Включена озвучка").font(.caption).foregroundStyle(.secondary)
        } else if translation.phase == .failed, !translation.message.isEmpty {
         Text(translation.message).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(translation.message)
        }
       }
       if let duration = item.duration, duration > 0 {
        ProgressView(value: min(item.currentTime, duration), total: duration)
        HStack { Text(time(item.currentTime)); Spacer(); Text(time(duration)) }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
       }
       HStack(spacing: 14) {
        Button { perform("seek", item: item, value: -10) } label: { Image(systemName: "gobackward.10") }.disabled(!item.canSeek).help("Назад на 10 секунд").accessibilityLabel("Назад на 10 секунд")
        Button { perform(item.paused || item.ended ? "play" : "pause", item: item) } label: { Image(systemName: item.paused || item.ended ? "play.fill" : "pause.fill").frame(width: 28) }.help(item.paused ? "Продолжить" : "Пауза").accessibilityLabel(item.paused ? "Продолжить" : "Пауза")
        Button { perform("seek", item: item, value: 10) } label: { Image(systemName: "goforward.10") }.disabled(!item.canSeek).help("Вперёд на 10 секунд").accessibilityLabel("Вперёд на 10 секунд")
        Spacer()
        SpringMenu(width: 106) { closeMenu in ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in Button("\(rate.formatted())×") { closeMenu(); perform("rate", item: item, value: rate) } } } label: { Text("\(item.rate.formatted())×").font(.caption) }.fixedSize()
        Button { perform("mute", item: item, value: !(item.muted || item.tabMuted)) } label: { Image(systemName: item.muted || item.tabMuted ? "speaker.slash" : "speaker.wave.2") }.help(item.muted || item.tabMuted ? "Включить звук" : "Выключить звук").accessibilityLabel(item.muted || item.tabMuted ? "Включить звук" : "Выключить звук")
       }.buttonStyle(.borderless).disabled(busy)
      }.padding(12).panelSurface(radius: 16)
     }
     if items.isEmpty { ContentUnavailableView("Нет воспроизведения", systemImage: "play.rectangle", description: Text("Запусти аудио или видео на странице.")) }
    }.padding(12)
   }.frame(height: items.isEmpty ? 180 : min(420, CGFloat(items.count) * 180 + 24))
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 8) }
   Divider()
   HStack {
    Button("Обновить") { Task { await refresh() } }.disabled(busy)
    Spacer()
    Button("Заглушить все вкладки") { for tab in model.tabs where tab.live && !tab.muted { model.toggleTabSound(tab.id) } }.disabled(model.tabs.allSatisfy { !$0.live || $0.muted })
   }.buttonStyle(.glass).padding(12)
  }.frame(width: 410).panelBackground()
   .task(id: model.profile) { repeat { if !busy { await refresh() }; do { try await Task.sleep(for: .seconds(2)) } catch { break } } while !Task.isCancelled }
   .onExitCommand { model.mediaPopoverOpen = false }
 }
}
