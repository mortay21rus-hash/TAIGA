import AppKit
import SwiftUI

struct DownloadPreferences: Decodable, Equatable, Sendable {
 let directory: String
 let askWhereToSave: Bool
 let canChangeDirectory: Bool
 let canChangePrompt: Bool
}

extension BrowserModel {
 func downloadPreferences(_ patch: [String: Any] = [:]) async throws -> DownloadPreferences {
  guard engineControlLive, extensionsReady, !isTransitioning, !closing,
        Set(patch.keys).isSubset(of: ["directory", "askWhereToSave"]) else { throw BrowserFailure(message: "Настройки загрузок пока недоступны") }
  let owner = profile, generation = engineControlGeneration
  if let value = patch["askWhereToSave"] {
   guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw BrowserFailure(message: "Нужно значение true или false") }
  }
  if let value = patch["directory"] {
   guard let path = value as? String, (path as NSString).isAbsolutePath, path.utf8.count <= 4096, !path.contains("\0") else { throw BrowserFailure(message: "Нужен полный путь к папке") }
   let writable = await Task.detached(priority: .userInitiated) {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue && FileManager.default.isWritableFile(atPath: path)
   }.value
   guard writable else { throw BrowserFailure(message: "Выбери существующую папку, в которую можно сохранять файлы") }
  }
  guard profile == owner, engineControlGeneration == generation, !isTransitioning, !closing else { throw CancellationError() }
  let pointer: UnsafeMutablePointer<CChar>?
  if patch.isEmpty { pointer = TAEngineCopyDownloadPreferences(profile) }
  else { pointer = TAEngineUpdateDownloadPreferences(profile, String(decoding: try JSONSerialization.data(withJSONObject: patch), as: UTF8.self)) }
  guard let pointer else { throw BrowserFailure(message: "Настройки загрузок недоступны") }
  defer { free(pointer) }
  let data = Data(String(cString: pointer).utf8)
  if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let error = object["error"] as? String { throw BrowserFailure(message: error) }
  return try JSONDecoder().decode(DownloadPreferences.self, from: data)
 }
}

@MainActor struct DownloadSettingsView: View {
 @Bindable var model: BrowserModel
 @State private var preferences: DownloadPreferences?
 @State private var busy = false
 @State private var error = ""
 private func load() async {
  let owner = model.profile, generation = model.engineControlGeneration
  do {
   let value = try await model.downloadPreferences()
   guard !Task.isCancelled, model.profile == owner, model.engineControlGeneration == generation else { return }
   preferences = value; error = ""
  } catch is CancellationError { }
  catch { if !Task.isCancelled, model.profile == owner, model.engineControlGeneration == generation { self.error = error.localizedDescription } }
 }
 private func apply(_ patch: [String: Any]) async {
  let owner = model.profile, generation = model.engineControlGeneration
  busy = true; defer { busy = false }
  do {
   let value = try await model.downloadPreferences(patch)
   guard !Task.isCancelled, model.profile == owner, model.engineControlGeneration == generation else { return }
   preferences = value; error = ""
  }
  catch is CancellationError { }
  catch { if model.profile == owner, model.engineControlGeneration == generation { self.error = error.localizedDescription } }
 }
 private func chooseFolder() {
  guard let window = model.settingsWindow, window.attachedSheet == nil, let preferences else { return }
  let owner = model.profile
  let panel = NSOpenPanel(); panel.title = BrowserUI.string("Папка загрузок"); panel.prompt = BrowserUI.string("Выбрать")
  panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
  panel.directoryURL = URL(fileURLWithPath: preferences.directory, isDirectory: true)
  panel.beginSheetModal(for: window) { response in
   guard response == .OK, let folder = panel.url, model.profile == owner else { return }
   Task { await apply(["directory": folder.path]) }
  }
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 12) {
   if let preferences {
    HStack {
     VStack(alignment: .leading, spacing: 4) {
      Text("Сохранять файлы в папку")
      Text(preferences.directory).font(.callout).foregroundStyle(.primary.opacity(0.78)).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
     }
     Spacer(); Button("Изменить…") { chooseFolder() }.disabled(busy || !preferences.canChangeDirectory)
    }
    Divider()
    Toggle("Всегда спрашивать, куда сохранять файлы", isOn: Binding(get: { preferences.askWhereToSave }, set: { value in Task { await apply(["askWhereToSave": value]) } })).disabled(busy || !preferences.canChangePrompt)
     .accessibilityIdentifier("settings.downloads.prompt")
    if !preferences.canChangeDirectory || !preferences.canChangePrompt { Text("Часть параметров задаёт политика или расширение.").font(.callout).foregroundStyle(.primary.opacity(0.78)) }
   } else if busy || !model.extensionsReady { ProgressView().controlSize(.small) }
   if !error.isEmpty { HStack { Text(error).font(.callout).foregroundStyle(.primary.opacity(0.78)); Spacer(); Button("Повторить") { Task { await load() } } } }
  }.task(id: model.profile + String(model.extensionsReady)) { preferences = nil; await load() }
 }
}
