import Darwin
import Foundation

@main struct TranslationWorkerTests {
 static func main() async throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: directory) }
  func worker(_ name: String, _ script: String) throws -> TranslationWorker {
   let executable = directory.appending(path: name)
   try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: executable)
   try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
   return TranslationWorker(executable: executable)
  }

  let earlyExit = try worker("early-exit", "exit 17")
  do {
   _ = try await earlyExit.run(.translate(source: "en", items: [
    .init(id: "one", text: String(repeating: "x", count: 380_000))
   ]))
   preconditionFailure("Failed worker returned a successful response")
  } catch TranslationWorkerError.unavailable {
   print("PASS early helper exit during a large request leaves the caller alive")
  }

  let refusal = try worker("provider-refusal", """
   /bin/cat >/dev/null
   printf '%s' '{"failed":{}}'
   """)
  guard case .failed = try await refusal.run(.translate(source: "uk", items: [
   .init(id: "owned", text: "Зустріч відбудеться в понеділок.")
  ])) else { preconditionFailure("A valid provider refusal was lost") }
  print("PASS a valid provider refusal is distinct from a dead helper")

  let hung = try worker("hung", "echo $$ > \"$0.pid\"; exec /bin/sleep 60")
  let pending = Task { try await hung.run(.availability(["en"])) }
  let pidFile = hung.executable.appendingPathExtension("pid")
  var pid: Int32?
  for _ in 0..<200 {
   if let text = try? String(contentsOf: pidFile, encoding: .utf8),
      let running = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
    pid = running
    break
   }
   try await Task.sleep(for: .milliseconds(10))
  }
  pending.cancel()
  do {
   _ = try await pending.value
   preconditionFailure("Cancelled worker returned a successful response")
  } catch is CancellationError {
   guard let pid else { preconditionFailure("Worker did not start") }
   precondition(kill(pid, 0) == -1 && errno == ESRCH, "Cancelled worker was not reaped")
   print("PASS cancelling a request reaps its hung helper")
  }

  let good = try worker("success", """
   /bin/cat >/dev/null
   printf '%s' '{"availability":{"_0":{"en":"installed"}}}'
   """)
  guard case .availability(let status) = try await good.run(.availability(["en"])),
        status["en"] == .installed else { preconditionFailure("The next helper request did not recover") }
  print("PASS a new helper succeeds after failure and cancellation")
 }
}
