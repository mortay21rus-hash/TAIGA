import AppKit
import Carbon

/// Only an explicit foreground request may enter Launch Services. The launch
/// no-op avoids the default reopen event and its tab/input restoration effects.
@MainActor func requestApplicationForeground() async throws {
 guard !NSApp.isActive else { return }
 let current = NSRunningApplication.current
 guard let identifier = Bundle.main.bundleIdentifier else {
  throw BrowserFailure(message: "Не удалось определить окно TAIGA для активации.")
 }
 // Self-activation may be refused while the exact-parent request from a small
 // signed helper succeeds. It accepts no target arguments and cannot pick peers.
 let helper = Process()
 helper.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TAIGA Activation")
 helper.standardInput = FileHandle.nullDevice
 helper.standardOutput = FileHandle.nullDevice; helper.standardError = FileHandle.nullDevice
 try helper.run()
 defer { if helper.isRunning { helper.terminate() } }
 let helperClock = ContinuousClock(), helperDeadline = ContinuousClock.now.advanced(by: .seconds(2))
 while helper.isRunning, helperClock.now < helperDeadline {
  try Task.checkCancellation()
  try await Task.sleep(for: .milliseconds(25))
 }
 guard !helper.isRunning else { throw BrowserFailure(message: "macOS не завершила запрос активации. Повтори команду.") }
 if NSApp.isActive { return }
 let peers = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
 guard peers.count == 1, peers.first?.processIdentifier == current.processIdentifier,
       current.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath() else {
  throw BrowserFailure(message: "Не удалось однозначно выбрать экземпляр TAIGA. Активируй нужное окно и повтори.")
 }
 let configuration = NSWorkspace.OpenConfiguration()
 configuration.activates = true
 configuration.addsToRecentItems = false
 configuration.promptsUserIfNeeded = false
 configuration.createsNewApplicationInstance = false
 configuration.allowsRunningApplicationSubstitution = false
 configuration.appleEvent = NSAppleEventDescriptor(
  eventClass: AEEventClass(kASAppleScriptSuite), eventID: AEEventID(kASLaunchEvent),
  targetDescriptor: NSAppleEventDescriptor(processIdentifier: current.processIdentifier),
  returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
 let activated = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
 guard activated.processIdentifier == current.processIdentifier else {
  throw BrowserFailure(message: "macOS выбрала другое окно TAIGA. Повтори команду в нужном браузере.")
 }
 let clock = ContinuousClock(), deadline = ContinuousClock.now.advanced(by: .seconds(3))
 while !NSApp.isActive, clock.now < deadline {
  try Task.checkCancellation()
  try await Task.sleep(for: .milliseconds(25))
 }
 guard NSApp.isActive else {
  throw BrowserFailure(message: "macOS не вывела браузер на передний план. Активируй окно TAIGA и повтори.")
 }
}
