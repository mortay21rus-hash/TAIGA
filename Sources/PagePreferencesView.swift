import AppKit
import SwiftUI

struct PagePreferences: Codable, Sendable {
 let languages: [String]
 let effectiveLanguages: [String]
 let openPDFExternally: Bool
 let modifiable: [String: Bool]
}
extension BrowserModel {
 func pagePreferences(_ patch: [String: Any]? = nil) throws -> PagePreferences {
  guard engineControlLive, extensionsReady, !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись запуска профиля") }
  let pointer: UnsafeMutablePointer<CChar>?
  if let patch { pointer = TAEngineUpdatePagePreferences(profile, String(decoding: try JSONSerialization.data(withJSONObject: patch), as: UTF8.self)) }
  else { pointer = TAEngineCopyPagePreferences(profile) }
  guard let pointer else { throw BrowserFailure(message: "Настройки страниц недоступны") }; defer { free(pointer) }
  let data = Data(String(cString: pointer).utf8)
  if let error = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String { throw BrowserFailure(message: error) }
  return try JSONDecoder().decode(PagePreferences.self, from: data)
 }
 func pagePreferencesCommand(_ arguments: [String: Any]) throws -> Any {
  let operation = arguments["operation"] as? String ?? "status"
  guard arguments["operation"] == nil || arguments["operation"] is String, ["status", "update"].contains(operation) else { throw BrowserFailure(message: "Неизвестное действие настроек страниц") }
  var patch = arguments; patch.removeValue(forKey: "operation")
  guard operation == "update" || patch.isEmpty else { throw BrowserFailure(message: "Лишние параметры чтения настроек") }
  let result = try pagePreferences(operation == "update" ? patch : nil)
  return try JSONSerialization.jsonObject(with: JSONEncoder().encode(result))
 }
}

@MainActor struct PagePreferencesView: View {
 @Bindable var model: BrowserModel
 var languages = false
 @State private var preferences: PagePreferences?
 @State private var error = ""
 private let options = ["ru", "en", "en-US", "en-GB", "de", "fr", "es", "it", "pt", "pt-BR", "zh-CN", "zh-TW", "ja", "ko", "uk", "be", "pl", "cs", "tr", "ar", "he", "hi", "th", "vi", "nl", "sv", "fi", "da", "nb", "el", "ro", "hu", "bg", "sk", "lt", "lv", "et", "ka", "hy", "az", "kk", "uz", "fa", "sr", "hr", "sl", "ca", "id", "ms"]
 private func name(_ code: String) -> String { BrowserUI.locale.localizedString(forIdentifier: code) ?? code }
 private func load() { do { preferences = try model.pagePreferences(); error = "" } catch { self.error = error.localizedDescription } }
 private func set(_ patch: [String: Any]) { do { preferences = try model.pagePreferences(patch); error = "" } catch { self.error = error.localizedDescription } }
 private func move(_ index: Int, by offset: Int) {
  guard let preferences, preferences.languages.indices.contains(index + offset) else { return }
  var values = preferences.languages; values.swapAt(index, index + offset); set(["languages": values])
 }
 var body: some View {
  VStack(alignment: .leading, spacing: 12) {
   if let preferences {
    if languages {
     Text("Сайты выбирают язык по этому списку, начиная с первого. Уже открытые страницы нужно перезагрузить.").font(.callout).foregroundStyle(.primary.opacity(0.78))
     ForEach(Array(preferences.languages.enumerated()), id: \.element) { index, code in
      HStack(spacing: 10) {
       VStack(alignment: .leading, spacing: 2) { Text(name(code)); Text(code).font(.callout).foregroundStyle(.primary.opacity(0.78)) }
       Spacer()
       Button { move(index, by: -1) } label: { Image(systemName: "arrow.up") }.help("Выше").accessibilityLabel("Поднять язык \(name(code))").disabled(index == 0)
       Button { move(index, by: 1) } label: { Image(systemName: "arrow.down") }.help("Ниже").accessibilityLabel("Опустить язык \(name(code))").disabled(index == preferences.languages.count - 1)
       Button { set(["languages": preferences.languages.filter { $0 != code }]) } label: { Image(systemName: "minus.circle") }.help("Удалить язык").accessibilityLabel("Удалить язык \(name(code))").disabled(preferences.languages.count <= 1)
      }.disabled(preferences.modifiable["languages"] != true)
     }
     SpringMenu { closeMenu in
      ForEach(options.filter { code in !preferences.languages.contains(where: { $0.caseInsensitiveCompare(code) == .orderedSame }) }.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }, id: \.self) { code in
       Button(name(code)) { closeMenu(); set(["languages": preferences.languages + [code]]) }
      }
     } label: { Label("Добавить язык", systemImage: "plus.circle") }.disabled(preferences.modifiable["languages"] != true || preferences.languages.count >= 20)
      .accessibilityIdentifier("settings.translation.languages")
     if preferences.languages != preferences.effectiveLanguages { Text("Действующий список для сайтов: \(preferences.effectiveLanguages.map(name).joined(separator: ", ")).").font(.callout).foregroundStyle(.primary.opacity(0.78)) }
    } else {
     Picker("PDF-файлы", selection: Binding(get: { preferences.openPDFExternally }, set: { set(["openPDFExternally": $0]) })) {
      Text("Открывать в TAIGA").tag(false); Text("Скачивать как файл").tag(true)
     }.disabled(preferences.modifiable["openPDFExternally"] != true)
      .accessibilityIdentifier("settings.downloads.pdf")
    }
   }
   if !model.extensionsReady { ProgressView().controlSize(.small) }
   if !error.isEmpty { HStack { Text(error).font(.callout).foregroundStyle(.primary.opacity(0.78)); Spacer(); Button("Повторить") { load() } } }
  }.task(id: model.profile + String(model.extensionsReady)) { preferences = nil; if model.extensionsReady { load() } }
   .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
    if let window = note.object as? NSWindow, window === model.settingsWindow, model.extensionsReady { load() }
   }
 }
}
