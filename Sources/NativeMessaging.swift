import Foundation
import Security
import AppKit

private enum ApplePasswordsHost {
 static let extensionID = "pejdijmoenmkgeppbflobdenhhabjlaj"
 static let name = "com.apple.passwordmanager"

 static func verifiedHelper() throws -> URL {
  let roots = ["/System/Library/CoreServices", "/System/Cryptexes/App/System/Library/CoreServices"]
  var requirement: SecRequirement?
  let identity = #"anchor apple and identifier = "com.apple.PasswordManagerBrowserExtensionHelper""#
  guard SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
        let requirement else { throw BrowserFailure(message: "Не удалось проверить подпись помощника Apple.") }
  for root in roots {
   let bundle = URL(fileURLWithPath: root, isDirectory: true)
    .appendingPathComponent("PasswordManagerBrowserExtensionHelper.app", isDirectory: true)
   let executable = bundle.appendingPathComponent("Contents/MacOS/PasswordManagerBrowserExtensionHelper")
   guard FileManager.default.isExecutableFile(atPath: executable.path) else { continue }
   var code: SecStaticCode?
   guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
         SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
   else { continue }
   return executable
  }
  throw BrowserFailure(message: "В этой системе не найден подписанный помощник приложения «Пароли».")
 }

 static func register(helper: URL, in directory: URL) throws {
  let manager = FileManager.default
  let folder = directory.standardizedFileURL.resolvingSymlinksInPath()
   .appendingPathComponent("Chromium/NativeMessagingHosts", isDirectory: true)
  guard folder.resolvingSymlinksInPath().path == folder.path else {
   throw BrowserFailure(message: "Каталог подключения «Паролей iCloud» находится вне профиля TAIGA.")
  }
  try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let manifest = folder.appendingPathComponent(name + ".json")
  if let values = try? manifest.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
     values.isSymbolicLink == true || values.isRegularFile == false {
   throw BrowserFailure(message: "Файл подключения «Паролей iCloud» имеет неподдерживаемый формат.")
  }
  let data = try JSONSerialization.data(withJSONObject: [
   "name": name, "description": "iCloud Passwords", "path": helper.path,
   "type": "stdio", "allowed_origins": ["chrome-extension://\(extensionID)/"],
  ], options: [.sortedKeys])
  if (try? Data(contentsOf: manifest)) != data { try data.write(to: manifest, options: .atomic) }
  try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
 }
}

extension BrowserModel {
 func connectApplePasswords() async throws {
  guard profile == "personal", extensionsReady, engineControlLive, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Подключение доступно в личном профиле после запуска расширений.")
  }
  let generation = engineControlGeneration
  let id = ApplePasswordsHost.extensionID
  var installed = try await refreshInstalledExtensions().first { $0.id == id }
  var hiddenSettings: NSWindow?
  defer {
   if !closing, !isTransitioning, generation == engineControlGeneration {
    hiddenSettings?.makeKeyAndOrderFront(nil)
   }
  }
  if installed == nil {
   _ = try ApplePasswordsHost.verifiedHelper()
   let job = try startExtensionPackage(id)
   if let settingsWindow, settingsWindow.isVisible {
    hiddenSettings = settingsWindow
    settingsWindow.orderOut(nil)
   }
   await extensionPackageTask?.value
   guard extensionPackageJob?.id == job.id, extensionPackageJob?.status == .succeeded else {
    throw BrowserFailure(message: "Установка «Паролей iCloud» не завершилась. Проверь расширение и попробуй снова.")
   }
   installed = try await refreshInstalledExtensions().first { $0.id == id }
  }
  guard profile == "personal", generation == engineControlGeneration, !isTransitioning, !closing else {
   throw CancellationError()
  }
  guard let installed, installed.unpacked == false else {
   throw BrowserFailure(message: "Подключение работает с официальным расширением «Пароли iCloud» из магазина.")
  }
  guard installed.enabled else {
   throw BrowserFailure(message: "Включи «Пароли iCloud» в менеджере расширений и повтори подключение.")
  }
  let helper = try ApplePasswordsHost.verifiedHelper()
  try ApplePasswordsHost.register(helper: helper, in: directory)
 }

 func installNativeBridges() {
  guard !AppConfiguration.isPrivate else { return }
  let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TAIGA FDM Bridge")
  guard FileManager.default.isExecutableFile(atPath: helper.path) else { return }
  do {
   let folder = directory.appendingPathComponent("Chromium/NativeMessagingHosts", isDirectory: true)
   try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
   let manifest: [String: Any] = ["name": "com.add0n.native_client", "description": "TAIGA Free Download Manager bridge", "path": helper.path, "type": "stdio", "allowed_origins": ["chrome-extension://\(FDMRequest.extensionID)/"]]
   let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
   let file = folder.appendingPathComponent("com.add0n.native_client.json")
   if (try? Data(contentsOf: file)) != data { try data.write(to: file, options: .atomic) }
   try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  } catch { status = "FDM: \(error.localizedDescription)" }
 }
}
