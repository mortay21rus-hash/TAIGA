import Foundation
@main struct FDMBridgeTests {
 static func main() throws {
  func check(_ condition: @autoclosure () -> Bool, _ name: String) { precondition(condition(), name); print("PASS \(name)") }
  let specification = try FDMRequest.plan(["method": "spec"])
  check(specification == .specification, "FDM bridge supports native-client capability probe")
  let literal = "https://example.test/file?literal=$(do-not-run)&value=a;b"
  let download = try FDMRequest.plan(["args": ["open", "-a", "Free Download Manager", literal], "script": "arbitrary code is never evaluated"])
  check(download == .download([literal]), "download URLs remain literal arguments and supplied scripts are ignored")
  let bad: [[String: Any]] = [
   ["args": ["/bin/sh", "-c", "echo unsafe"]],
   ["args": ["open", "-a", "Terminal", "https://example.test"]],
   ["args": ["open", "-a", "Free Download Manager", "file:///etc/passwd"]],
   ["args": ["open", "-a", "Free Download Manager", "javascript:alert(1)"]],
   ["args": ["open", "-a", "Free Download Manager", "--args"]],
   ["args": ["open", "-a", "Free Download Manager"]],
   ["method": "eval", "script": "arbitrary code"],
   ["args": ["open", "-a", "Free Download Manager"] + Array(repeating: "https://example.test", count: 65)]
  ]
  for value in bad { do { _ = try FDMRequest.plan(value); fatalError("unsafe native request accepted") } catch {} }
  print("PASS FDM bridge rejects other executables/apps, local files, scripts, options and oversized batches")
  check(FDMRequest.allowedOrigin("chrome-extension://jlodlegnpjplclncjkgolcmdhjmlokna/"), "only the migrated FDM extension may invoke its native bridge")
  check(!FDMRequest.allowedOrigin("chrome-extension://another-extension/"), "another extension cannot invoke the FDM bridge")
 }
}
