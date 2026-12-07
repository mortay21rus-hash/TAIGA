import Foundation
import AppKit

private final class MiniIconRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
 let host: String
 init(host: String) { self.host = host }
 func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
  let url = request.url
  completionHandler(url?.host == host && ["https", "http"].contains(url?.scheme ?? "") && url?.user == nil && url?.password == nil ? request : nil)
 }
}
enum MiniAppFavicon {
 static func png(_ data: Data, maximumSourceDimension: Int = 4096) -> Data? {
  FaviconImage.png(data, maximumSourceDimension: maximumSourceDimension)
 }
 static func links(_ data: Data, page: URL) -> [URL] {
  guard data.count <= 262_144, let text = String(data: data, encoding: .utf8),
        let tags = try? NSRegularExpression(pattern: "<link\\b[^>]{0,2048}>", options: .caseInsensitive),
        let rel = try? NSRegularExpression(pattern: "\\brel\\s*=\\s*['\"]([^'\"]+)['\"]", options: .caseInsensitive),
        let href = try? NSRegularExpression(pattern: "\\bhref\\s*=\\s*['\"]([^'\"]+)['\"]", options: .caseInsensitive) else { return [] }
  func value(_ pattern: NSRegularExpression, _ tag: String) -> String? {
   guard let match = pattern.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)), let range = Range(match.range(at: 1), in: tag) else { return nil }; return String(tag[range])
  }
  return tags.matches(in: text, range: NSRange(text.startIndex..., in: text)).prefix(32).compactMap { match in
   guard let range = Range(match.range, in: text) else { return nil }; let tag = String(text[range])
   guard let role = value(rel, tag)?.lowercased(), role.contains("icon"), role != "mask-icon", let address = value(href, tag),
         let url = URL(string: address.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: page)?.absoluteURL,
         url.host == page.host, ["http", "https"].contains(url.scheme ?? ""), url.user == nil, url.password == nil,
         url.pathExtension.lowercased() != "svg" else { return nil }; return url
  }
 }
 static func fetch(_ address: String) async -> Data? {
  guard let page = URL(string: address), let host = page.host, var origin = URLComponents(url: page, resolvingAgainstBaseURL: true) else { return nil }
  origin.path = "/"; origin.query = nil; origin.fragment = nil
  guard let root = origin.url else { return nil }
  let configuration = URLSessionConfiguration.ephemeral
  configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCache = nil
  configuration.timeoutIntervalForRequest = 8; configuration.timeoutIntervalForResource = 12
  let session = URLSession(configuration: configuration, delegate: MiniIconRedirects(host: host), delegateQueue: nil)
  defer { session.invalidateAndCancel() }
  func read(_ url: URL) async throws -> (Data, URL) {
   var request = URLRequest(url: url); request.httpShouldHandleCookies = false
   let (stream, response) = try await session.bytes(for: request)
   guard let response = response as? HTTPURLResponse, response.statusCode == 200, response.expectedContentLength <= 262_144 else { throw URLError(.badServerResponse) }
   var bytes = Data()
   for try await byte in stream { guard bytes.count < 262_144, !Task.isCancelled else { throw URLError(.dataLengthExceedsMaximum) }; bytes.append(byte) }
   return (bytes, response.url ?? url)
  }
  if let result = try? await read(root.appendingPathComponent("favicon.ico")), let image = png(result.0) { return image }
  guard !Task.isCancelled, let document = try? await read(root) else { return nil }
  for icon in links(document.0, page: document.1).prefix(3) {
   guard !Task.isCancelled else { return nil }
   if let result = try? await read(icon), let image = png(result.0) { return image }
  }
  return nil
 }
}
extension BrowserModel {
 var miniAppIconTaskKey: String { profile + "|" + String(miniApps.showRail) + "|" + miniApps.apps.map { $0.id + $0.url }.joined(separator: "|") }
 func miniAppIconFile(_ id: String) -> URL { directory.appendingPathComponent("miniapp-icons-\(profile)", isDirectory: true).appendingPathComponent(id + ".png") }
 func saveMiniAppIcon(_ data: Data, id: String) {
  guard let png = MiniAppFavicon.png(data), let image = NSImage(data: png) else { return }
  miniAppIcons[id] = image
  let file = miniAppIconFile(id)
  do {
   try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
   try png.write(to: file, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  } catch { /* Keep the already decoded in-memory icon if its cache is unavailable. */ }
 }
 func loadMiniAppIcons() async {
  guard miniApps.showRail else { return }
  let owner = profile, revision = miniAppIconRevision
  var missing: [MiniApp] = []
  for app in miniApps.apps where miniAppIcons[app.id] == nil {
   let file = miniAppIconFile(app.id)
   if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65_536, let bytes = try? Data(contentsOf: file), let data = MiniAppFavicon.png(bytes), let image = NSImage(data: data) { miniAppIcons[app.id] = image }
   else if let bytes = tabs.first(where: { URL(string: $0.url)?.host == URL(string: app.url)?.host && $0.faviconData != nil })?.faviconData { saveMiniAppIcon(bytes, id: app.id) }
   else { missing.append(app) }
  }
  await withTaskGroup(of: (MiniApp, Data?).self) { group in
   var index = 0
   func enqueue() { if index < missing.count { let app = missing[index]; index += 1; group.addTask { (app, await MiniAppFavicon.fetch(app.url)) } } }
   for _ in 0..<min(3, missing.count) { enqueue() }
   for await (app, data) in group {
    guard profile == owner, miniAppIconRevision == revision, !Task.isCancelled else { group.cancelAll(); return }
    if miniApps.apps.contains(where: { $0.id == app.id && $0.url == app.url }), miniAppIcons[app.id] == nil, let data { saveMiniAppIcon(data, id: app.id) }
    enqueue()
   }
  }
 }
}
