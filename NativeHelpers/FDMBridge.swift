import Foundation
import Security
import Darwin

private func verifyApplication() throws {
 let url = URL(fileURLWithPath: FDMRequest.applicationPath, isDirectory: true)
 var code: SecStaticCode?, requirement: SecRequirement?
 let expected = "anchor apple generic and identifier \"org.freedownloadmanager.fdm6\" and certificate leaf[subject.OU] = \"8CK79SY7LA\""
 guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
  SecRequirementCreateWithString(expected as CFString, [], &requirement) == errSecSuccess,
  let code, let requirement,
  SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else {
  throw NSError(domain: "TAIGA.FDM", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не найдена корректно подписанная Free Download Manager в папке Программы."])
 }
}
private func openDownloads(_ links: [String]) throws -> Int32 {
 try verifyApplication()
 let process = Process(), finished = DispatchSemaphore(value: 0)
 process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
 process.arguments = ["-a", FDMRequest.applicationPath] + links
 process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
 process.terminationHandler = { _ in finished.signal() }
 try process.run()
 if finished.wait(timeout: .now() + 10) == .timedOut {
  if process.isRunning { process.terminate() }
  if finished.wait(timeout: .now() + 1) == .timedOut && process.isRunning { kill(process.processIdentifier, SIGKILL) }
  return 1
 }
 return process.terminationStatus
}
private func readExactly(_ count: Int) throws -> Data? {
 var data = Data()
 while data.count < count {
  guard let next = try FileHandle.standardInput.read(upToCount: count - data.count), !next.isEmpty else { return nil }
  data.append(next)
 }
 return data
}
private func reply(_ value: [String: Any]) throws {
 let data = try JSONSerialization.data(withJSONObject: value)
 var length = UInt32(data.count).littleEndian
 var packet = withUnsafeBytes(of: &length) { Data($0) }; packet.append(data)
 try FileHandle.standardOutput.write(contentsOf: packet)
}
@main struct FDMBridge {
 static func main() {
  guard CommandLine.arguments.count >= 2, FDMRequest.allowedOrigin(CommandLine.arguments[1]) else { return }
  do {
   while let prefix = try readExactly(4) {
    let length = prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
    guard length > 0, length <= 1_048_576, let data = try readExactly(Int(length)),
     let request = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
    do {
     switch try FDMRequest.plan(request) {
     case .specification: try reply(["version": "1.0.0", "host": "TAIGA FDM Bridge", "capabilities": ["fdm"]])
     case .download(let links):
      let status = try openDownloads(links)
      try reply(["code": status, "stderr": status == 0 ? "" : "Не удалось передать ссылки в Free Download Manager."])
     }
    } catch { try reply(["code": 1, "error": error.localizedDescription]) }
   }
  } catch { return }
 }
}
