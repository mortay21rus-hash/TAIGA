import Foundation

enum FDMRequest {
 static let extensionID = "jlodlegnpjplclncjkgolcmdhjmlokna"
 static let applicationPath = "/Applications/Free Download Manager.app"
 enum Plan: Equatable { case specification, download([String]) }
 enum Failure: LocalizedError {
  case unsupported
  var errorDescription: String? { "Мост TAIGA поддерживает только передачу ссылок в Free Download Manager." }
 }
 static func allowedOrigin(_ origin: String) -> Bool { origin == "chrome-extension://\(extensionID)/" }
 static func plan(_ message: [String: Any]) throws -> Plan {
  if message["method"] as? String == "spec" { return .specification }
  guard message["method"] == nil, let arguments = message["args"] as? [String], (4...67).contains(arguments.count),
   ["open", "/usr/bin/open"].contains(arguments[0]), arguments[1] == "-a",
   ["Free Download Manager", applicationPath].contains(arguments[2]) else { throw Failure.unsupported }
  let links = Array(arguments.dropFirst(3))
  guard !links.isEmpty, links.count <= 64, links.allSatisfy({ link in
   guard link.utf8.count <= 16384, !link.contains("\0"), let url = URLComponents(string: link),
    ["http", "https", "ftp", "magnet"].contains(url.scheme?.lowercased() ?? "") else { return false }
   return url.scheme?.lowercased() == "magnet" ? !(url.query ?? "").isEmpty : !(url.host ?? "").isEmpty
  }) else { throw Failure.unsupported }
  // The add0n extension sends JavaScript for its generic Node host. This bridge
  // deliberately ignores it and uses only the fixed, validated FDM operation.
  return .download(links)
 }
}
