import AppKit
import SwiftUI

struct AppLinkChoice: Codable, Identifiable {
 let origin: String
 let scheme: String
 let application: String?
 var id: String { origin + "|" + scheme }
}

struct AppLinksSnapshot: Codable {
 let profile: String
 let items: [AppLinkChoice]
}

extension BrowserModel {
 func appLinks() throws -> AppLinksSnapshot {
  guard !AppConfiguration.isPrivate, engineControlLive, !isTransitioning, !closing,
        let pointer = TAEngineCopyAppLinks(profile) else {
   throw BrowserFailure(message: "Правила открытия приложений недоступны.")
  }
  defer { free(pointer) }
  let data = Data(String(cString: pointer).utf8)
  return AppLinksSnapshot(profile: profile, items: try JSONDecoder().decode([AppLinkChoice].self, from: data))
 }

 func resetAppLink(profile owner: String, origin: String, scheme: String) throws -> AppLinksSnapshot {
  guard !AppConfiguration.isPrivate, engineControlLive, !isTransitioning, !closing, owner == profile,
        !origin.utf8.contains(0), !scheme.utf8.contains(0), TAEngineResetAppLink(profile, origin, scheme) else {
   throw BrowserFailure(message: "Не удалось сбросить правило. Обнови список и попробуй снова.")
  }
  return try appLinks()
 }

 func appLinksCommand(_ arguments: [String: Any]) throws -> Any {
  let snapshot: AppLinksSnapshot
  if arguments.isEmpty || (arguments.count == 1 && arguments["operation"] as? String == "status") {
   snapshot = try appLinks()
  } else if arguments.count == 4, arguments["operation"] as? String == "reset",
            let owner = arguments["profile"] as? String, let origin = arguments["origin"] as? String,
            let scheme = arguments["scheme"] as? String {
   snapshot = try resetAppLink(profile: owner, origin: origin, scheme: scheme)
  } else {
   throw BrowserFailure(message: "Неверные параметры правил открытия приложений.")
  }
  return try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot))
 }
}

@MainActor struct AppLinksView: View {
 let model: BrowserModel
 @State private var snapshot: AppLinksSnapshot?
 @State private var error = ""

 private func refresh() {
  do { snapshot = try model.appLinks(); error = "" }
  catch { snapshot = nil; self.error = error.localizedDescription }
 }

 var body: some View {
  VStack(alignment: .leading, spacing: 12) {
   if let snapshot, snapshot.profile == model.profile {
    if snapshot.items.isEmpty {
     Text("Нет сохранённых правил.").foregroundStyle(.secondary)
    }
    if snapshot.items.contains(where: { $0.application == nil }) {
     Text("Для правил без выбранного приложения TAIGA запросит подтверждение при открытии ссылки.")
      .font(.callout).foregroundStyle(.primary.opacity(0.78))
    }
    ForEach(snapshot.items) { choice in
     HStack {
      VStack(alignment: .leading, spacing: 2) {
       Text(choice.origin)
       Text(choice.scheme + " · " + (choice.application ?? "Требуется подтверждение"))
        .font(.callout).foregroundStyle(.primary.opacity(0.78))
      }
      Spacer()
      Button("Сбросить") {
       do {
        self.snapshot = try model.resetAppLink(profile: snapshot.profile, origin: choice.origin, scheme: choice.scheme)
        error = ""
       } catch { self.error = error.localizedDescription }
      }
      .accessibilityLabel("Сбросить правило для \(choice.scheme) на \(choice.origin)")
     }
    }
   }
   if !error.isEmpty {
    HStack {
     Text(error).font(.callout).foregroundStyle(.primary.opacity(0.78))
     Spacer()
     Button("Обновить список", action: refresh)
    }
   }
  }
  .task(id: model.profile + String(model.engineControlLive)) {
   if model.engineControlLive { refresh() }
  }
  .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
   if let window = note.object as? NSWindow, window === model.settingsWindow, model.engineControlLive { refresh() }
  }
 }
}
