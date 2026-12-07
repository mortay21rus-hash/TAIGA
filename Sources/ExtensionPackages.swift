import Foundation
import CryptoKit

enum ExtensionPackageFailure: LocalizedError {
 case input, engineVersion, origin, size, truncated, response, versionCheck
 var errorDescription: String? {
  switch self {
  case .input: "Нужна ссылка Chrome Web Store или полный идентификатор расширения."
  case .engineVersion: "Не удалось определить версию браузерной платформы для магазина расширений."
  case .origin: "Загрузка расширения перенаправлена за пределы официального сервера Google."
  case .size: "Пакет расширения больше допустимых 64 МБ."
  case .truncated: "Сервер вернул неполный пакет расширения."
  case .response: "Магазин не вернул пакет расширения. Попробуй позже."
  case .versionCheck: "Не удалось проверить версию расширения в магазине."
  }
 }
}
struct ExtensionStoreRequest: Sendable {
 static let endpoint = "https://clients2.google.com/service/update2/crx"
 let id: String
 let chromiumVersion: String
 static func validID(_ value: String) -> Bool { value.utf8.count == 32 && value.utf8.allSatisfy { (97...112).contains($0) } }
 init(_ value: String, chromiumVersion: String) throws {
  let parts = chromiumVersion.split(separator: ".", omittingEmptySubsequences: false)
  guard parts.count == 4,
        parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
  else { throw ExtensionPackageFailure.engineVersion }
  self.chromiumVersion = chromiumVersion
  let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
  if Self.validID(input) { id = input; return }
  guard let url = URL(string: input), url.scheme == "https", url.host == "chromewebstore.google.com", url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { throw ExtensionPackageFailure.input }
  let components = url.path.split(separator: "/")
  guard (2...3).contains(components.count), components.first == "detail", let last = components.last, Self.validID(String(last)) else { throw ExtensionPackageFailure.input }
  id = String(last)
 }
 var downloadURL: URL {
  storeURL(response: "redirect", query: "id=\(id)&installsource=ondemand&uc")
 }
 // A public catalog lookup uses a fixed baseline and sends no installed version or ping.
 var versionURL: URL { storeURL(response: nil, query: "id=\(id)&v=0.0.0.0&uc") }
 private func storeURL(response: String?, query: String) -> URL {
  var parts = URLComponents(string: Self.endpoint)!
  var items = [URLQueryItem(name: "prodversion", value: chromiumVersion), .init(name: "acceptformat", value: "crx3"), .init(name: "x", value: query)]
  if let response { items.insert(.init(name: "response", value: response), at: 0) }
  parts.queryItems = items
  return parts.url!
 }
 static func allowsDownload(_ url: URL) -> Bool {
  url.scheme == "https" && ["clients2.google.com", "clients2.googleusercontent.com"].contains(url.host) && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
 }
}

private func storeSessionConfiguration(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) -> URLSessionConfiguration {
 let configuration = URLSessionConfiguration.ephemeral
 configuration.httpCookieStorage = nil
 configuration.urlCredentialStorage = nil
 configuration.urlCache = nil
 configuration.httpShouldSetCookies = false
 configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
 configuration.timeoutIntervalForRequest = requestTimeout
 configuration.timeoutIntervalForResource = resourceTimeout
 return configuration
}

enum ExtensionStoreVersion {
 private final class StoreOrigin: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
   completionHandler(nil)
  }
 }
 private static let session = URLSession(configuration: storeSessionConfiguration(requestTimeout: 8, resourceTimeout: 12),
                                         delegate: StoreOrigin(), delegateQueue: nil)
 private static let maximumBytes = 32 * 1024

 static func latest(for request: ExtensionStoreRequest) async throws -> String? {
  let url = request.versionURL
  let (bytes, response) = try await session.bytes(from: url)
  guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
        response.expectedContentLength <= Int64(maximumBytes) else {
   bytes.task.cancel(); throw ExtensionPackageFailure.versionCheck
  }
  var data = Data()
  for try await byte in bytes {
   guard data.count < maximumBytes else { bytes.task.cancel(); throw ExtensionPackageFailure.versionCheck }
   data.append(byte)
  }
  return try parse(data, id: request.id)
 }

 static func parse(_ data: Data, id: String) throws -> String? {
  guard data.count <= maximumBytes, let text = String(data: data, encoding: .utf8), !text.contains("<!DOCTYPE"),
        let root = try XMLDocument(xmlString: text, options: [.nodeLoadExternalEntitiesNever]).rootElement(),
        root.name == "gupdate", root.uri == "http://www.google.com/update2/response" else { throw ExtensionPackageFailure.versionCheck }
  let apps = root.elements(forName: "app")
  guard apps.count == 1, let app = apps.first, app.attribute(forName: "appid")?.stringValue == id else { throw ExtensionPackageFailure.versionCheck }
  let appStatus = app.attribute(forName: "status")?.stringValue
  if appStatus == "error-unknownApplication" { return nil }
  let checks = app.elements(forName: "updatecheck")
  guard appStatus == "ok", checks.count == 1, let check = checks.first else { throw ExtensionPackageFailure.versionCheck }
  let status = check.attribute(forName: "status")?.stringValue
  if status == "noupdate" { return nil }
  guard status == "ok", let version = check.attribute(forName: "version")?.stringValue,
        ExtensionCodeStore.versionComponents(version) != nil else { throw ExtensionPackageFailure.versionCheck }
  return version
 }
}
struct DownloadedExtensionPackage: Sendable {
 let id: String
 let file: URL
 let sha256: String
 let bytes: Int
 func remove() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
}
// Owned by a single background URLSession delegate queue, never MainActor.
final class ExtensionPackageWriter {
 static let maximumBytes = 64 * 1024 * 1024
 private let id: String, file: URL, limit: Int
 private let handle: FileHandle
 private var digest = SHA256(), bytes = 0
 private var finished = false
 init(id: String, root: URL, limit: Int = maximumBytes) throws {
  guard ExtensionStoreRequest.validID(id), limit > 0, limit <= Self.maximumBytes else { throw ExtensionPackageFailure.input }
  self.id = id; self.limit = limit
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let folder = root.appendingPathComponent("package-" + UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  file = folder.appendingPathComponent("extension.crx")
  guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
   try? FileManager.default.removeItem(at: folder); throw CocoaError(.fileWriteUnknown)
  }
  do { handle = try FileHandle(forWritingTo: file) }
  catch { try? FileManager.default.removeItem(at: folder); throw error }
 }
 func append(_ data: Data) throws {
  guard !finished, data.count <= limit - bytes else { throw ExtensionPackageFailure.size }
  try handle.write(contentsOf: data); digest.update(data: data); bytes += data.count
 }
 func finish() throws -> DownloadedExtensionPackage {
  guard !finished, bytes >= 12 else { throw ExtensionPackageFailure.truncated }
  try handle.synchronize(); try handle.close(); finished = true
  return .init(id: id, file: file, sha256: digest.finalize().map { String(format: "%02x", $0) }.joined(), bytes: bytes)
 }
 func discard() {
  try? handle.close(); finished = true
  try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
 }
 deinit { if !finished { discard() } }
}

final class ExtensionPackageDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
 private let request: ExtensionStoreRequest, root: URL
 private let lock = NSLock()
 private var task: URLSessionDataTask?, cancelled = false
 // The following state is used only on the serial delegate queue after start.
 private var session: URLSession?
 private var writer: ExtensionPackageWriter?
 private var continuation: CheckedContinuation<DownloadedExtensionPackage, Error>?
 private var failure: Error?, redirects = 0
 init(request: ExtensionStoreRequest, root: URL) { self.request = request; self.root = root }
 func run() async throws -> DownloadedExtensionPackage {
  try await withTaskCancellationHandler {
   try await withCheckedThrowingContinuation { continuation in
    self.continuation = continuation
    let configuration = storeSessionConfiguration(requestTimeout: 30, resourceTimeout: 120)
    let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .utility
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue); self.session = session
    var download = URLRequest(url: request.downloadURL); download.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    let task = session.dataTask(with: download)
    lock.withLock { self.task = task; if cancelled { task.cancel() } else { task.resume() } }
   }
  } onCancel: { self.cancel() }
 }
 private func cancel() { lock.withLock { cancelled = true; task?.cancel() } }
 func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
  redirects += 1
  guard redirects <= 5, let url = newRequest.url, ExtensionStoreRequest.allowsDownload(url) else {
   failure = ExtensionPackageFailure.origin; completionHandler(nil); task.cancel(); return
  }
  completionHandler(newRequest)
 }
 func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
  do {
   guard let response = response as? HTTPURLResponse, let url = response.url, ExtensionStoreRequest.allowsDownload(url), response.statusCode == 200 else { throw ExtensionPackageFailure.response }
   guard response.expectedContentLength <= Int64(ExtensionPackageWriter.maximumBytes) else { throw ExtensionPackageFailure.size }
   writer = try ExtensionPackageWriter(id: request.id, root: root); completionHandler(.allow)
  } catch { failure = error; completionHandler(.cancel) }
 }
 func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
  do { guard let writer else { throw ExtensionPackageFailure.response }; try writer.append(data) }
  catch { failure = error; dataTask.cancel() }
 }
 func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
  defer { self.session = nil; session.finishTasksAndInvalidate() }
  guard let continuation else { return }; self.continuation = nil
  do {
   if let failure = failure ?? error { throw failure }
   guard let writer else { throw ExtensionPackageFailure.response }
   continuation.resume(returning: try writer.finish())
  } catch { writer?.discard(); continuation.resume(throwing: error) }
 }
}
