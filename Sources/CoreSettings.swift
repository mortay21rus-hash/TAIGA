import Foundation

enum CoreSettingsPage: String {
 case searchEngines
 case appearance
 case savedZoom = "content/zoomLevels"
}

extension BrowserModel {
 func evaluateCoreSettings(_ page: CoreSettingsPage, expression: String) async throws -> Any {
  guard !AppConfiguration.isPrivate, engineControlLive, extensionsReady, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Настройки доступны в обычном окне после запуска профиля.")
  }
  guard !coreSettingsBusy, coreSettingsWorker == nil else {
   throw BrowserFailure(message: "Дождись завершения предыдущего изменения настроек.")
  }
  let owner = profile, generation = engineControlGeneration
  let worker = BrowserInstance(id: "core-settings-" + UUID().uuidString, generation: UUID().uuidString)
  func checkProfile() throws {
   try Task.checkCancellation()
   guard owner == profile, generation == engineControlGeneration, !isTransitioning, !closing else { throw CancellationError() }
  }
  coreSettingsBusy = true; coreSettingsWorker = worker; coreSettingsReady = false
  defer { coreSettingsBusy = false }
  TAEngineCreate(worker.id, owner, "chrome://settings/" + page.rawValue, worker.generation)
  let value: Any
  do {
   for _ in 0..<160 {
    try checkProfile()
    guard coreSettingsWorker == worker else { throw CancellationError() }
    if coreSettingsReady { break }
    try await Task.sleep(for: .milliseconds(50))
   }
   guard coreSettingsReady else { throw BrowserFailure(message: "Не удалось открыть настройки профиля.") }
   var loaded = false
   for _ in 0..<100 {
    try checkProfile()
    guard coreSettingsWorker == worker else { throw CancellationError() }
    let condition = "location.origin==='chrome://settings' && document.readyState==='complete'"
    let ready = try await devtools(worker.id, "Runtime.evaluate", ["expression": condition, "returnByValue": true], timeout: 3)
    if (ready["result"] as? [String: Any])?["value"] as? Bool == true { loaded = true; break }
    try await Task.sleep(for: .milliseconds(50))
   }
   try checkProfile()
   guard loaded, coreSettingsWorker == worker else { throw BrowserFailure(message: "Настройки профиля не загрузились.") }
   let result = try await devtools(worker.id, "Runtime.evaluate", ["expression": expression, "returnByValue": true, "awaitPromise": true], timeout: 10)
   if let details = result["exceptionDetails"] as? [String: Any] {
    let reason = ((details["exception"] as? [String: Any])?["description"] as? String)?.components(separatedBy: .newlines).first
    throw BrowserFailure(message: String((reason ?? "Не удалось изменить настройку.").prefix(400)))
   }
   guard let result = (result["result"] as? [String: Any])?["value"] else {
    throw BrowserFailure(message: "Не удалось подтвердить состояние настройки.")
   }
   value = result
  } catch {
   await closeCoreSettings(worker)
   throw error
  }
  await closeCoreSettings(worker)
  try checkProfile()
  return value
 }
 private func closeCoreSettings(_ worker: BrowserInstance) async {
  guard coreSettingsWorker == worker else { return }
  TAEngineClose(worker.id)
  for _ in 0..<60 {
   if coreSettingsWorker != worker { return }
   await withCheckedContinuation { continuation in DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { continuation.resume() } }
  }
 }
}
