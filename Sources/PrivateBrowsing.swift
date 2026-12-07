import AppKit

private final class PrivateControlDelegate: NSObject, URLSessionTaskDelegate {
 func urlSession(_ session: URLSession, task: URLSessionTask,
                 willPerformHTTPRedirection response: HTTPURLResponse,
                 newRequest request: URLRequest,
                 completionHandler: @escaping (URLRequest?) -> Void) {
  completionHandler(nil)
 }
}

/// Private windows use the same signed executable and an independent, in-memory
/// request context. No application or user-profile copy is made.
@MainActor final class PrivateWindows {
 struct Window {
  let id: UUID
  let process: Process
  var directory: URL { AppConfiguration.privateDirectory(id) }
 }
 private var windows: [UUID: Window] = [:]
 private var quitting = false
 weak var model: BrowserModel?
 init(model: BrowserModel) { self.model = model }
 var hasWindows: Bool { windows.values.contains { $0.process.isRunning } }

 static func websiteURL(_ value: Any?) throws -> URL? {
  guard let value else { return nil }
  guard let text = value as? String, let url = BrowserAddress.external(text),
   ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw BrowserFailure(message: "Нужна ссылка на сайт http или https") }
  return url
 }
 func open(url: URL? = nil) async throws -> [String: Any] {
  let destination = try Self.websiteURL(url?.absoluteString)
  guard let executable = Bundle.main.executableURL else { throw BrowserFailure(message: "Не найдено приложение TAIGA") }
  let id = UUID(), process = Process()
  process.executableURL = executable
  process.arguments = ["--taiga-private-session=" + id.uuidString]
  var environment = ProcessInfo.processInfo.environment
  environment.removeValue(forKey: "TAIGA_DATA_DIR"); environment.removeValue(forKey: "TAIGA_DEFAULTS_SUITE")
  process.environment = environment
  // CEF's log belongs to the disposable private root, not the parent's log.
  process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
  let item = Window(id: id, process: process)
  process.terminationHandler = { [weak self] _ in Task { @MainActor in await self?.finished(item) } }
  try process.run(); windows[id] = item
  for _ in 0..<150 {
   guard process.isRunning else { throw BrowserFailure(message: "Не удалось открыть окно инкогнито") }
   if let _ = try? await send(["action": "status"], to: item) {
    if let destination { _ = try await send(["action": "navigate", "url": destination.absoluteString], to: item) }
    return row(item)
   }
   try await Task.sleep(for: .milliseconds(100))
  }
  // The process remains tracked; never kill a window that may hold user input.
  throw BrowserFailure(message: "Окно инкогнито ещё запускается.")
 }
 private func row(_ item: Window) -> [String: Any] {
  ["id": item.id.uuidString, "pid": Int(item.process.processIdentifier), "directory": item.directory.path]
 }
 private func send(_ command: [String: Any], to item: Window) async throws -> Any {
  guard item.process.isRunning else { throw BrowserFailure(message: "Окно инкогнито закрыто") }
  let data = try Data(contentsOf: item.directory.appendingPathComponent("control.json"))
  guard let control = try JSONSerialization.jsonObject(with: data) as? [String: String],
        let text = control["port"], let port = UInt16(text), port > 0, let token = control["token"],
        control["bundle"] == Bundle.main.bundleIdentifier else { throw BrowserFailure(message: "Окно инкогнито ещё запускается") }
  var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/command")!)
  request.httpMethod = "POST"; request.timeoutInterval = 32
  request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
  request.setValue("application/json", forHTTPHeaderField: "Content-Type")
  request.httpBody = try JSONSerialization.data(withJSONObject: command)
  let configuration = URLSessionConfiguration.ephemeral
  configuration.connectionProxyDictionary = [:]
  let session = URLSession(configuration: configuration, delegate: PrivateControlDelegate(), delegateQueue: nil)
  defer { session.finishTasksAndInvalidate() }
  let (body, response) = try await session.data(for: request)
  guard (response as? HTTPURLResponse)?.statusCode == 200,
        let result = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw BrowserFailure(message: "Окно инкогнито не ответило") }
  if let error = result["error"] as? String { throw BrowserFailure(message: error) }
  return result["result"] ?? NSNull()
 }
 func command(_ parameters: [String: Any]) async throws -> Any {
  switch parameters["operation"] as? String ?? "list" {
  case "list": return windows.values.filter { $0.process.isRunning }.map(row)
  case "open": return try await open(url: Self.websiteURL(parameters["url"]))
  case "close", "command":
   guard let text = parameters["id"] as? String, let id = UUID(uuidString: text), let item = windows[id] else { throw BrowserFailure(message: "Окно инкогнито не найдено") }
   let command = parameters["operation"] as? String == "close" ? ["action": "quit"] : parameters["command"] as? [String: Any]
   guard let command else { throw BrowserFailure(message: "Нужна команда для окна инкогнито") }
   return try await send(command, to: item)
  default: throw BrowserFailure(message: "Неизвестная операция инкогнито")
  }
 }
 /// Normal close requests preserve CEF's beforeunload/unsaved-editor decisions.
 func closeBeforeQuit() -> Bool {
  guard hasWindows else { return false }
  guard !quitting else { return true }
  quitting = true
  Task {
   defer { quitting = false }
   do {
    for item in windows.values where item.process.isRunning { _ = try await send(["action": "quit"], to: item) }
    for _ in 0..<150 {
     if !hasWindows { model?.quit(); return }
     try await Task.sleep(for: .milliseconds(100))
    }
    model?.status = "Заверши или отмени диалог в окне инкогнито перед выходом"
   } catch { model?.status = "Не удалось закрыть окно инкогнито: \(error.localizedDescription)" }
  }
  return true
 }
 private func finished(_ item: Window) async {
  windows.removeValue(forKey: item.id)
  // The native normal-exit guard removes the root after CefShutdown. After a
  // crash wait for every open descriptor before removing our own unique root.
  for _ in 0..<30 {
   guard FileManager.default.fileExists(atPath: item.directory.path) else { return }
   let probe = Process(); probe.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
   probe.arguments = ["-t", "+D", item.directory.path]
   probe.standardOutput = FileHandle.nullDevice; probe.standardError = FileHandle.nullDevice
   do {
    try probe.run()
    while probe.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    if probe.terminationStatus == 1 {
     try FileManager.default.removeItem(at: item.directory)
     return
    }
   } catch { model?.status = "Не удалось удалить временные данные инкогнито"; return }
   try? await Task.sleep(for: .milliseconds(200))
  }
  model?.status = "Временные данные инкогнито ещё используются системным процессом"
 }
}

extension WindowCoordinator {
 func openPrivateURL(_ text: String) {
  guard canRunBrowserCommands else { return }
  do {
   let url = try PrivateWindows.websiteURL(text)
   Task { do { _ = try await privateWindows.open(url: url) } catch { model.status = error.localizedDescription } }
  } catch { model.status = error.localizedDescription }
 }
 @objc func privateWindowAction() {
  guard canRunBrowserCommands else { return }
  Task { do { _ = try await privateWindows.open() } catch { model.status = error.localizedDescription } }
 }
 func closePrivateWindowsBeforeQuit() -> Bool { privateWindows.closeBeforeQuit() }
}
