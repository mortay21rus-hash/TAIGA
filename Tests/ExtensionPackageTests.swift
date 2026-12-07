import Foundation
@main struct ExtensionPackageTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let version = "156.0.8078.88"
  func rejected(_ input: String) -> Bool { do { _ = try ExtensionStoreRequest(input, chromiumVersion: version); return false } catch { return true } }
  let id = "pejdijmoenmkgeppbflobdenhhabjlaj"
  let candidate = try ExtensionStoreRequest(id, chromiumVersion: version)
  let versionParameter = URLComponents(url: candidate.downloadURL, resolvingAgainstBaseURL: false)?
   .queryItems?.first { $0.name == "prodversion" }?.value
  check(versionParameter == version, "store requests declare the selected engine release")
  let lookup = URLComponents(url: candidate.versionURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
  check(lookup.first { $0.name == "x" }?.value == "id=\(id)&v=0.0.0.0&uc" && !lookup.contains { $0.name == "response" },
        "checking updates sends a public baseline rather than asking for CRX bytes or sending installation state")
  func metadata(_ app: String) -> Data {
   Data("<gupdate xmlns='http://www.google.com/update2/response' protocol='2.0'>\(app)</gupdate>".utf8)
  }
  let offer = "<app appid='\(id)' status='ok'><updatecheck status='ok' version='3.10.0'/></app>"
  check(try ExtensionStoreVersion.parse(metadata(offer), id: id) == "3.10.0", "a matching store manifest yields its offered version")
  let absent = metadata("<app appid='\(id)' status='error-unknownApplication'/>")
  check(try ExtensionStoreVersion.parse(absent, id: id) == nil, "an unknown store extension yields no offer")
  let noUpdate = metadata("<app appid='\(id)' status='ok'><updatecheck status='noupdate'/></app>")
  check(try ExtensionStoreVersion.parse(noUpdate, id: id) == nil, "a store response can legitimately omit an offer")
  let malformed = [metadata(offer + offer), metadata(offer.replacingOccurrences(of: id, with: String(repeating: "a", count: 32))),
                   metadata(offer.replacingOccurrences(of: "3.10.0", with: "3.010.0")), Data("<!DOCTYPE gupdate><gupdate/>".utf8)]
  for data in malformed {
   do { _ = try ExtensionStoreVersion.parse(data, id: id); preconditionFailure("invalid store response accepted") }
   catch ExtensionPackageFailure.versionCheck { print("PASS ambiguous, mismatched or invalid metadata is rejected") }
  }
  do {
   _ = try ExtensionStoreRequest(id, chromiumVersion: "156..8078.88")
   preconditionFailure("invalid engine version accepted")
  } catch ExtensionPackageFailure.engineVersion { print("PASS malformed engine version cannot become a store request") }
  check(candidate.id == id, "a complete Chromium store ID selects only that package")
  check(try ExtensionStoreRequest("https://chromewebstore.google.com/detail/icloud-passwords/" + id + "?hl=ru", chromiumVersion: version).id == id, "an official detail URL resolves to its exact extension ID")
  for bad in ["", "abc", String(repeating: "q", count: 32), id.uppercased(), "https://example.com/" + id,
              "https://chromewebstore.google.com.evil.test/detail/" + id,
              "https://user@chromewebstore.google.com/detail/" + id,
              "http://chromewebstore.google.com/detail/" + id,
              "https://chromewebstore.google.com:444/detail/" + id,
              "https://chromewebstore.google.com/not-detail/" + id] {
   check(rejected(bad), "non-store or malformed package input is refused: \(bad)")
  }
  check(ExtensionStoreRequest.allowsDownload(URL(string: "https://clients2.googleusercontent.com/crx/file.crx")!), "official CRX delivery origin is allowed")
  for bad in ["http://clients2.google.com/x", "https://clients2.googleusercontent.com.evil.test/x", "https://user:pass@clients2.google.com/x", "https://clients2.google.com:444/x", "file:///tmp/package.crx"] {
   check(!ExtensionStoreRequest.allowsDownload(URL(string: bad)!), "redirect cannot escape the official HTTPS origins: \(bad)")
  }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-package-tests-" + UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let writer = try ExtensionPackageWriter(id: id, root: root)
  try writer.append(Data("Cr24abcdefghijkl".utf8))
  let result = try writer.finish()
  check(result.id == id && result.bytes == 16 && result.sha256 == "5dacf30b287b7f3ec6e87759dad081ddaf0bfdea8a17f71684c69b98be2a65ad", "staging receipt binds the exact written bytes, package ID and SHA256")
  let attributes = try FileManager.default.attributesOfItem(atPath: result.file.path)
  check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "downloaded package is private to the current user")
  result.remove()
  check(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty, "completed staging is removed only by its explicit owner")
  let oversized = try ExtensionPackageWriter(id: id, root: root, limit: 16)
  try oversized.append(Data(repeating: 1, count: 16))
  var refused = false; do { try oversized.append(Data([2])) } catch { refused = true }
  oversized.discard()
  let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
  check(refused && remaining.isEmpty, "streaming size limit refuses the first excess byte and cleans its private staging")
  let short = try ExtensionPackageWriter(id: id, root: root)
  try short.append(Data([1, 2, 3])); refused = false
  do { _ = try short.finish() } catch { refused = true }
  short.discard()
  check(refused, "a truncated response cannot produce an installable receipt")
 }
}
