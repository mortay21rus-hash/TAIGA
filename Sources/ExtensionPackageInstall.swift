import Foundation
import CoreFoundation

enum ExtensionPackageApproval {
 static let title = "Установка расширения"
 // Keep a visible browser surface for the engine's original permission prompt.
 static let url = "data:text/html;charset=utf-8;base64," + Data("""
 <!doctype html>
 <html lang="ru">
 <meta charset="utf-8">
 <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
 <title>Установка расширения</title>
 <style>
 :root { color-scheme: light dark; font: 16px -apple-system, sans-serif; background: Canvas; color: CanvasText }
 body { margin: 0; min-height: 100vh; display: grid; place-items: center }
 main { max-width: 36rem; text-align: center; padding: 2rem }
 h1 { font-size: 1.65rem; margin: .75rem 0 }
 .brand { font-weight: 600; letter-spacing: .18em }
 p { color: GrayText }
 </style>
 <main>
 <span class="brand">TAIGA</span>
 <h1>Установка расширения</h1>
 <p>Проверь разрешения в окне установки.</p>
 </main>
 </html>
 """.utf8).base64EncodedString()
}

typealias ExtensionPackageLoader = @Sendable (ExtensionStoreRequest, URL) async throws -> DownloadedExtensionPackage
struct ChromiumCommandFailure: LocalizedError { let message: String; var errorDescription: String? { message } }
struct ExtensionPackageJob: Codable, Sendable, Identifiable {
 enum Status: String, Codable, Sendable {
  case downloading, permission, succeeded, failed, cancelled, uncertain
  case pendingActivation = "pending_activation"
 }
 let id: String, profile: String, extensionID: String
 var status: Status
 var version = "", message = ""
 var managerTab: String?
}
extension BrowserModel {
 @discardableResult func startExtensionPackage(_ input: String) throws -> ExtensionPackageJob {
  guard !isTransitioning, !closing, !extensionPackageBusy, !historyImportBusy, !extensionsLoading else { throw BrowserFailure(message: "Дождись завершения текущей операции") }
  guard engine.features.verifiedPackageInstalls, engine.features.browserProtocolControl, engineControlLive, extensionsReady else { throw BrowserFailure(message: "Нужен движок TAIGA с проверкой подписанных пакетов расширений") }
  let request = try ExtensionStoreRequest(input, chromiumVersion: engine.chromiumVersion)
  guard request.id != ExtensionIdentity.bundledVideoTranslatorID else { throw BrowserFailure(message: "Встроенный перевод видео обновляется вместе с TAIGA") }
  let job = ExtensionPackageJob(id: UUID().uuidString, profile: profile, extensionID: request.id, status: .downloading)
  let revision = sessionImportRevision, root = directory.appendingPathComponent("ExtensionDownloads"), loader = packageLoader
  extensionPackageBusy = true; extensionPackageJob = job
  extensionPackageTask = Task {
   var package: DownloadedExtensionPackage?, dispatched = false, keepPackage = false
   var approvalTab: BrowserTab?
   defer {
    if !keepPackage {
     package?.remove()
     if let approvalTab, approvalTab.isExtensionApproval { close(approvalTab.id) }
    }
    extensionPackageBusy = false; extensionPackageTask = nil
    if let operation = deferredCloseOperation { deferredCloseOperation = nil; requestTransition(operation) }
   }
   do {
    let worker = Task.detached(priority: .utility) { try await loader(request, root) }
    package = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    try Task.checkCancellation()
    guard let package, package.id == request.id, profile == job.profile, revision == sessionImportRevision, deferredCloseOperation == nil, !closing else { throw CancellationError() }
    let manager = newTab(ExtensionPackageApproval.url)
    approvalTab = manager
    extensionPackageJob?.managerTab = manager.id
    coordinator?.showBrowser(activate: true)
    // CEF creation is asynchronous; a live Swift tab is not yet a ready target.
    var ready = false
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while clock.now < deadline {
     try Task.checkCancellation()
     guard current?.instance == manager.instance, manager.live, profile == job.profile, deferredCloseOperation == nil else { throw CancellationError() }
     if let response = try? await devtools(manager.id, "Target.getTargetInfo", timeout: 1),
        let info = response["targetInfo"] as? [String: Any], info["url"] as? String == ExtensionPackageApproval.url {
      ready = true; break
     }
     try await Task.sleep(for: .milliseconds(50))
    }
    guard ready, current?.instance == manager.instance, manager.isExtensionApproval else {
     throw BrowserFailure(message: "Вкладка подтверждения установки недоступна.")
    }
    try Task.checkCancellation()
    extensionPackageJob?.status = .permission; dispatched = true
    let result = try await devtools(manager.id, "Extensions.installPackage", ["path": package.file.path, "id": package.id, "sha256": package.sha256], timeout: 300)
    guard profile == job.profile, revision == sessionImportRevision, result["id"] as? String == request.id, let version = result["version"] as? String, !version.isEmpty else { throw BrowserFailure(message: "TAIGA не подтвердила идентификатор и версию установленного расширения") }
    let pendingActivation: Bool
    if let raw = result["pendingActivation"] {
     guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
      throw BrowserFailure(message: "TAIGA не подтвердила статус активации расширения")
     }
     pendingActivation = flag.boolValue
    } else { pendingActivation = false }
    extensionPackageJob?.status = pendingActivation ? .pendingActivation : .succeeded
    extensionPackageJob?.version = version
    let message = pendingActivation ? "Обновление \(version) ожидает активации. Текущая версия продолжает работать." : "Расширение установлено: \(version)"
    extensionPackageJob?.message = message; status = message
   } catch {
    let authoritative = error is ChromiumCommandFailure
    let cancelled = !dispatched && (error is CancellationError || (error as NSError).code == NSURLErrorCancelled)
    keepPackage = dispatched && !authoritative
    extensionPackageJob?.status = cancelled ? .cancelled : keepPackage ? .uncertain : .failed
    let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    let message = cancelled ? "Установка отменена до запуска установщика." : keepPackage ? "Результат установки не подтверждён. Проверь менеджер расширений. \(detail)" : detail.isEmpty ? "Установка отменена или отклонена." : "Установка не завершена: \(detail)"
    extensionPackageJob?.message = message; status = message
   }
  }
  return job
 }
 func cancelExtensionPackage() {
  guard extensionPackageBusy else { return }
  if extensionPackageJob?.status == .permission, let id = extensionPackageJob?.managerTab,
     let tab = tabs.first(where: { $0.id == id }), closeCoordinator.request(tab.instance, purpose: .tab) { TAEngineClose(id) }
  else { extensionPackageTask?.cancel() }
 }
 var extensionPackageControlStatus: [String: Any] {
  ["available": engine.features.verifiedPackageInstalls, "running": extensionPackageBusy,
   "job": extensionPackageJob.flatMap { try? JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? [:]]
 }
 func extensionPackageCommand(_ arguments: [String: Any]) throws -> Any {
  let operation = arguments["operation"] as? String
  if operation == "install" {
   guard let source = arguments["source"] as? String else { throw ExtensionPackageFailure.input }
   return try JSONSerialization.jsonObject(with: JSONEncoder().encode(startExtensionPackage(source)))
  }
  if let id = arguments["jobID"] as? String, id != extensionPackageJob?.id { throw BrowserFailure(message: "Операция установки расширения не найдена") }
  if operation == "cancel_install" {
   guard arguments["jobID"] as? String == extensionPackageJob?.id, extensionPackageJob != nil else { throw BrowserFailure(message: "Нужен идентификатор текущей установки") }
   cancelExtensionPackage()
  } else if operation != "install_status" { throw BrowserFailure(message: "Неизвестная операция установки расширения") }
  return extensionPackageControlStatus
 }
}
