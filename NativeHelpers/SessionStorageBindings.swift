// Export native identifiers from a bounded, caller-owned SNSS snapshot.
// The explicit session-plan mode is for private migration pipes only.
// The ordinary address/history import intentionally keeps ignoring this metadata.
import Foundation
import CryptoKit
import Darwin

@main struct SessionStorageBindings {
 private struct Export: Encodable {
  let version = 1
  let sessionSHA256: String
  let sourceIdentitySHA256: String
  let importedTabs: Int
  let bindings: [String: String]
  let unboundTabIDs: [String]
  let savedSessionJSON: String?
  let savedSessionSHA256: String?
 }
 private struct Validation: Encodable {
  let version = 1
  let savedSessionSHA256: String
  let tabIDs: [String]
  let selected: String?
 }
 private static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
 private static func readInput(limit: Int) throws -> Data {
  var data = Data()
  while let chunk = try FileHandle.standardInput.read(upToCount: min(1024 * 1024, limit + 1 - data.count)), !chunk.isEmpty {
   data.append(chunk)
   guard data.count <= limit else { throw SessionImportFailure.tooLarge }
  }
  return data
 }
 private static func write<T: Encodable>(_ value: T) throws {
  let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
  var output = try encoder.encode(value); output.append(10)
  try FileHandle.standardOutput.write(contentsOf: output)
 }
 static func main() {
  do {
   if CommandLine.arguments == [CommandLine.arguments[0], "--validate-saved-session"] {
    let data = try readInput(limit: 20 * 1024 * 1024)
    let session = try JSONDecoder().decode(SavedSession.self, from: data)
    let ids = session.tabs.map(\.id)
    guard ids.count <= 4096, Set(ids).count == ids.count,
          session.tabs.allSatisfy({ !$0.id.isEmpty && $0.id.utf8.count <= 512 && !$0.id.contains("\0") && !$0.url.isEmpty }) else { throw SessionImportFailure.invalid }
    try write(Validation(savedSessionSHA256: sha256(data), tabIDs: ids,
     selected: session.selected.flatMap { ids.contains($0) ? $0 : nil }))
    return
   }
   let arguments = Array(CommandLine.arguments.dropFirst())
   let includePlan = arguments.count >= 2 && arguments[1] == "--include-session-plan"
   guard arguments.count == 1 || (includePlan && arguments.count == 2) ||
         (includePlan && arguments.count == 4 && arguments[2] == "--favicon-cache") else { throw SessionImportFailure.invalid }
   let faviconCache = arguments.count == 4 ? arguments[3] : nil
   if let faviconCache {
    guard faviconCache.hasPrefix("/"), faviconCache.utf8.count <= 4096, !faviconCache.contains("\0") else { throw SessionImportFailure.invalid }
   }
   let identity = CommandLine.arguments[1]
   guard identity.hasPrefix("/"), identity.utf8.count <= 4096, !identity.contains("\0") else { throw SessionImportFailure.invalid }
   let snapshot = try readInput(limit: ChromiumSessionImport.maximumBytes)
   let session = try ChromiumSessionImport.parse(snapshot, sourceID: identity, includeStorageBindings: true)
   let icons: [String: Data]
   if let faviconCache {
    icons = (try? HistoryImport.readFavicons(URL(fileURLWithPath: faviconCache), addresses: session.tabs.map(\.url)) {
     FaviconImage.png($0, maximumSourceDimension: 256)
    }) ?? [:]
   } else { icons = [:] }
   let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
   let plan = includePlan ? SavedSession(tabs: session.tabs.map {
    SavedTab(id: $0.id, url: $0.url, title: $0.title, pinned: $0.pinned, favicon: icons[$0.url], navigationTrail: $0.navigationTrail)
   }, selected: session.selectedID) : nil
   let planData = try plan.map { try encoder.encode($0) }
   if let planData, planData.count > 20 * 1024 * 1024 { throw SessionImportFailure.tooLarge }
   let result = Export(sessionSHA256: sha256(snapshot), sourceIdentitySHA256: sha256(Data(identity.utf8)),
    importedTabs: session.tabs.count, bindings: session.sessionStorageBindings,
    unboundTabIDs: session.tabs.map(\.id).filter { session.sessionStorageBindings[$0] == nil },
    savedSessionJSON: planData.map { String(decoding: $0, as: UTF8.self) }, savedSessionSHA256: planData.map(sha256))
   try write(result)
  } catch {
   // Errors must not echo source paths, page state or website values.
   try? FileHandle.standardError.write(contentsOf: Data("Cannot export consistent native session bindings\n".utf8))
   exit(1)
  }
 }
}
