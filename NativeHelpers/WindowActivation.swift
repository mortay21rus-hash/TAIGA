import AppKit
import Darwin
import MachO

/// An explicit foreground request for the signed browser that launched us.
/// No target PID, application URL or page content is accepted from arguments.
@main struct WindowActivationHelper {
 @MainActor static func main() async {
  guard CommandLine.arguments.count == 1, getppid() > 1,
        let parent = NSRunningApplication(processIdentifier: getppid()), !parent.isTerminated,
        let identifier = parent.bundleIdentifier,
        ["app.taiga.browser", "app.taiga.browser.agent", "app.taiga.browser.dev"].contains(identifier),
        let bundle = parent.bundleURL?.standardizedFileURL.resolvingSymlinksInPath(),
        parent.executableURL?.standardizedFileURL.resolvingSymlinksInPath()
          == bundle.appendingPathComponent("Contents/MacOS/TAIGA") else { exit(64) }
  var size: UInt32 = 0
  _ = _NSGetExecutablePath(nil, &size)
  guard size > 0, size <= 1_048_576 else { exit(64) }
  var path = [CChar](repeating: 0, count: Int(size))
  guard _NSGetExecutablePath(&path, &size) == 0 else { exit(64) }
  let executable = path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
  guard URL(fileURLWithPath: executable).standardizedFileURL.resolvingSymlinksInPath()
    == bundle.appendingPathComponent("Contents/Helpers/TAIGA Activation") else { exit(64) }
  if !parent.isActive { _ = parent.activate(options: []) }
  let clock = ContinuousClock(), deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while !parent.isActive, !parent.isTerminated, clock.now < deadline {
   do { try await Task.sleep(for: .milliseconds(25)) } catch { exit(1) }
  }
  exit(parent.isActive && !parent.isTerminated ? 0 : 1)
 }
}
