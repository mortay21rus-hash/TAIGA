import Foundation
extension Notification.Name {
 static let taigaShowTabOverview = Notification.Name("taiga.tabOverview")
 static let taigaNewTabGroup = Notification.Name("taiga.newTabGroup")
}
struct SavedTab: Codable, Equatable { var id: String; var url: String; var title: String; var pinned: Bool; var scroll: ScrollPosition? = nil; var favicon: Data? = nil; var navigationTrail: NavigationTrail? = nil; var groupID: String? = nil; var muted: Bool? = nil }
struct BrowserTabGroup: Codable, Equatable, Identifiable, Sendable {
 var id: String = UUID().uuidString
 var title: String = "Новая группа"
 var color: String = "blue"
 static let colors = ["blue", "green", "orange", "purple", "pink", "gray"]
}
struct SavedSession: Codable, Equatable { var tabs: [SavedTab]; var selected: String?; var groups: [BrowserTabGroup]? = nil; var activeGroup: String? = nil }
struct NavigationTrail: Codable, Equatable, Sendable {
 struct Entry: Codable, Equatable, Sendable {
  let url: String
  let title: String
  init?(url: String, title: String) {
   guard url.utf8.count <= 4096, !url.utf8.contains(0), let components = URLComponents(string: url),
         ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
         components.host?.isEmpty == false, components.user == nil, components.password == nil else { return nil }
   let fragmentParameters = components.fragment?.split(whereSeparator: { $0 == "&" || $0 == "?" })
    .map { String($0.split(separator: "=", maxSplits: 1).first ?? "") } ?? []
   let parameters = (components.queryItems?.map(\.name) ?? []) + fragmentParameters
   guard parameters.allSatisfy({ !NavigationTrail.authorizationParameters.contains($0.lowercased()) }) else { return nil }
   self.url = url; self.title = title.utf8.count <= 512 ? title : ""
  }
 }
 private static let authorizationParameters: Set<String> = ["code", "access_token", "id_token", "ticket", "password", "session", "auth_token", "oauth_token", "sso_token", "refresh_token"]
 private static let depth = 6
 let entries: [Entry]
 let selected: Int
 init?(entries: [Entry?], selected: Int) {
  guard entries.indices.contains(selected), let current = entries[selected] else { return nil }
  let back = entries[..<selected].reversed().lazy.compactMap { $0 }.prefix(Self.depth).reversed()
  let forward = entries[(selected + 1)...].lazy.compactMap { $0 }.prefix(Self.depth)
  guard !back.isEmpty || !forward.isEmpty else { return nil }
  self.entries = Array(back) + [current] + Array(forward); self.selected = back.count
 }
 func validated(for url: String) -> Self? {
  guard matches(url),
        entries.count <= 2 * Self.depth + 1 else { return nil }
  return Self(entries: entries.map { Entry(url: $0.url, title: $0.title) }, selected: selected)
 }
 func matches(_ url: String) -> Bool { entries.indices.contains(selected) && entries[selected].url == url }
}
enum TabGeometry {
 static let minimumWidth = 154.0, gap = 6.0, height = 32.0
 static func columns(width: Double) -> Int { max(1, Int((max(width, 1) + gap) / (minimumWidth + gap))) }
 static func rows(width: Double, count: Int) -> Int { max(1, Int(ceil(Double(count) / Double(columns(width: width))))) }
}
enum BrowserAddress {
 static let extensionManager = "taiga://extensions/"
 static let internalHosts: Set<String> = ["history", "settings", "extensions", "downloads", "bookmarks", "flags", "version", "credits", "policy", "inspect"]
 private static func internalURL(_ value: String, from: String, to: String) -> URL? {
  guard var parts = URLComponents(string: value), parts.scheme?.lowercased() == from,
        let host = parts.host?.lowercased(), internalHosts.contains(host),
        parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
  parts.scheme = to; parts.host = host
  return parts.url
 }
 static func internalDisplayURL(_ value: String) -> String? { internalURL(value, from: "chrome", to: "taiga")?.absoluteString }
 static func suggestionURL(_ value: String) -> URL? {
  external(value) ?? internalDisplayURL(canonicalTabURL(value)).flatMap(URL.init(string:))
 }
 private static func extensionManagerURL(_ input: String, from: String, to: String) -> URL? {
  guard var parts = URLComponents(string: input), parts.scheme?.lowercased() == from,
        parts.host?.lowercased() == "extensions", parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
  parts.scheme = to
  parts.host = "extensions"
  return parts.url
 }
 static func extensionManagerDisplayURL(_ input: String) -> String? {
  extensionManagerURL(input, from: "chrome", to: "taiga")?.absoluteString
 }
 static func canonicalTabURL(_ value: String) -> String {
  if let internalPage = internalURL(value, from: "taiga", to: "chrome") { return internalPage.absoluteString }
  guard let url = URL(string: value), url.scheme?.lowercased() == "chrome", url.host?.lowercased() == "newtab",
        ["", "/"].contains(url.path), url.query == nil, url.fragment == nil else { return value }
  return "taiga://newtab"
 }
 static func external(_ input: String) -> URL? {
  guard input.utf8.count <= 131_072, let url = URL(string: input), let scheme = url.scheme?.lowercased() else { return nil }
  if scheme == "http" || scheme == "https" { return url.host?.isEmpty == false ? url : nil }
  if scheme == "file", url.host == nil || url.host == "" || url.host == "localhost" { return url }
  return nil
 }
 static func resolve(_ input: String, searchEngine: String = "yandex", searchTemplate: String? = nil) -> URL {
  let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
  if let internalPage = internalURL(s, from: "taiga", to: "chrome") { return internalPage }
  if let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https", "file", "chrome", "chrome-extension", "about", "view-source"].contains(scheme) { return u }
  if !s.contains(where: { $0.isWhitespace }), s.contains(".") || s.hasPrefix("localhost") || s.hasPrefix("127.0.0.1") {
   let prefix = s.hasPrefix("localhost") || s.hasPrefix("127.0.0.1") ? "http://" : "https://"
   if let u = URL(string: prefix + s) { return u }
  }
  if let searchTemplate, let address = searchURL(template: searchTemplate, query: s) { return address }
  let providers = ["google": ("https://www.google.com/search", "q"), "duckduckgo": ("https://duckduckgo.com/", "q")]
  let provider = providers[searchEngine] ?? ("https://yandex.ru/search/", "text")
  var c = URLComponents(string: provider.0)!; c.queryItems = [URLQueryItem(name: provider.1, value: s)]
  return c.url!
 }
 static func searchURL(template: String, query: String) -> URL? {
  let template = template.replacingOccurrences(of: "{google:baseURL}", with: "https://www.google.com/")
   .replacingOccurrences(of: "{inputEncoding}", with: "UTF-8").replacingOccurrences(of: "%s", with: "{searchTerms}")
  guard template.contains("{searchTerms}") else { return nil }
  let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
  guard let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
  let parts = template.components(separatedBy: "{searchTerms}").map { $0.replacingOccurrences(of: "\\{[^{}]+\\}", with: "", options: .regularExpression) }
  guard let url = URL(string: parts.joined(separator: encoded)), ["https", "http"].contains(url.scheme ?? ""), url.host?.isEmpty == false else { return nil }
  return url
 }
}
enum SleepPolicy {
 static func canSleep(active: Bool, pinned: Bool, audible: Bool, loading: Bool, protected: Bool) -> Bool { !active && !pinned && !audible && !loading && !protected }
}

struct TabPlacement: Equatable { var x: Double; var y: Double; var width: Double }
enum CompactChrome {
 static func placements(width: Double, itemWidths: [Double]) -> [TabPlacement] {
  let available = max(64, width), leading = min(92.0, available - 40)
  func pack(reserveEveryRow: Bool) -> [TabPlacement] {
   var x = leading, y = 4.0
   var result: [TabPlacement] = []
   for item in itemWidths {
    let w = min(item, available - (reserveEveryRow ? leading + 8 : 16))
    if x + w > available - 8 { x = reserveEveryRow ? leading : 8; y += 32 }
    result.append(.init(x: x, y: y, width: w)); x += w + 4
   }
   return result
  }
  let natural = pack(reserveEveryRow: false)
  // A later row can scroll underneath the fixed native window controls.
  return (natural.last?.y ?? 4) > 36 ? pack(reserveEveryRow: true) : natural
 }
 static func height(width: Double, itemWidths: [Double], bookmarks: Bool = false) -> Double {
  let lastY = placements(width: width, itemWidths: itemWidths).last?.y ?? 4
  return min(lastY, 36) + 32 + 44 + (bookmarks ? 24 : 0)
 }
}
