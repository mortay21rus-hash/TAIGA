import Foundation

extension BrowserModel {
 @discardableResult func refreshInstalledExtensions() async throws -> [InstalledExtensionInfo] {
  guard engine.usesPersistentExtensions, extensionsReady, engineControlLive, !isTransitioning else { return [] }
  let owner = profile, generation = engineControlGeneration
  let result = try await devtools(engineControlID, "Extensions.getExtensions")
  guard profile == owner, generation == engineControlGeneration, !isTransitioning else { throw CancellationError() }
  let values = try JSONDecoder().decode([InstalledExtensionInfo].self, from: JSONSerialization.data(withJSONObject: result["extensions"] ?? []))
  installedExtensions = values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  return installedExtensions
 }
 func invokeExtension(_ extensionID: String) async throws {
  guard engine.features.browserProtocolControl, extensionsReady, !isTransitioning,
   let tab = current, tab.live, !tab.isNewTab else { throw BrowserFailure(message: "Открой сайт и дождись загрузки расширений") }
  let instance = tab.instance, owner = profile
  let enabled = try await refreshInstalledExtensions().contains { $0.id == extensionID && $0.enabled }
  guard enabled else { throw BrowserFailure(message: "Расширение отключено или не установлено") }
  let info = try await devtools(tab.id, "Target.getTargetInfo")
  guard let page = info["targetInfo"] as? [String: Any], let pageID = page["targetId"] as? String, let url = page["url"] as? String else { throw BrowserFailure(message: "Не удалось определить текущую страницу") }
  let windowInfo = try await devtools(tab.id, "Browser.getWindowForTarget", ["targetId": pageID])
  guard let window = windowInfo["windowId"] as? Int else { throw BrowserFailure(message: "Окно страницы не найдено") }
  let targets = try await devtools(tab.id, "Target.getTargets", ["filter": [["type": "tab", "exclude": false]]])
  var candidates: [ExtensionActionTarget] = []
  for target in targets["targetInfos"] as? [[String: Any]] ?? [] {
   guard target["type"] as? String == "tab", target["url"] as? String == url,
    target["browserContextId"] as? String == page["browserContextId"] as? String,
    (target["embedderData"] as? [String: Any])?["tabActive"] as? Bool == true,
    let id = target["targetId"] as? String else { continue }
   let targetWindow = try await devtools(tab.id, "Browser.getWindowForTarget", ["targetId": id])
   if let number = targetWindow["windowId"] as? Int { candidates.append(.init(id: id, url: url, context: target["browserContextId"] as? String, active: true, window: number)) }
  }
  guard let targetID = ExtensionTargetSelection.choose(pageURL: url, context: page["browserContextId"] as? String, window: window, candidates: candidates),
   selected == instance.id, current?.instance == instance, profile == owner, !isTransitioning else { throw BrowserFailure(message: "Вкладка изменилась. Нажми на расширение ещё раз.") }
  select(tab.id)
  _ = try await devtools(tab.id, "Extensions.triggerAction", ["id": extensionID, "targetId": targetID])
 }
}
