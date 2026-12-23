import AppKit
import SwiftUI

enum PageFontKey: String, CaseIterable, Identifiable, Sendable {
 case defaultFontSize, fixedFontSize, minimumFontSize
 var id: Self { self }
 var range: ClosedRange<Int> { self == .minimumFontSize ? 0...24 : 10...32 }
 var title: String { BrowserUI.string(sourceTitle) }
 private var sourceTitle: String {
  switch self { case .defaultFontSize: "Обычный текст"; case .fixedFontSize: "Моноширинный текст"; case .minimumFontSize: "Минимальный размер" }
 }
}
struct PageFontPreferences: Decodable, Sendable {
 let defaultFontSize: Int
 let fixedFontSize: Int
 let minimumFontSize: Int
 let modifiable: [String: Bool]
 subscript(_ key: PageFontKey) -> Int {
  switch key { case .defaultFontSize: defaultFontSize; case .fixedFontSize: fixedFontSize; case .minimumFontSize: minimumFontSize }
 }
 var controlRow: [String: Any] {
  ["defaultFontSize": defaultFontSize, "fixedFontSize": fixedFontSize, "minimumFontSize": minimumFontSize, "modifiable": modifiable]
 }
}
extension BrowserModel {
 func pageFontPreferences(key: PageFontKey? = nil, value: Int? = nil) throws -> PageFontPreferences {
  guard engineControlLive, extensionsReady, !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись запуска профиля") }
  if let key {
   guard let value, key.range.contains(value), TAEngineSetFontPreference(profile, key.rawValue, Int32(value)) else { throw BrowserFailure(message: "Не удалось изменить размер шрифта. Возможно, им управляет политика или расширение.") }
  } else if value != nil { throw BrowserFailure(message: "Выбери параметр шрифта") }
  guard let pointer = TAEngineCopyFontPreferences(profile) else { throw BrowserFailure(message: "Настройки шрифтов недоступны") }
  defer { free(pointer) }
  return try JSONDecoder().decode(PageFontPreferences.self, from: Data(String(cString: pointer).utf8))
 }
}

@MainActor struct PageFontSettingsView: View {
 @Bindable var model: BrowserModel
 @State private var preferences: PageFontPreferences?
 @State private var error = ""
 private func refresh() {
  do { preferences = try model.pageFontPreferences(); error = "" }
  catch { self.error = error.localizedDescription }
 }
 private func set(_ key: PageFontKey, _ value: Int) {
  do { preferences = try model.pageFontPreferences(key: key, value: value); error = "" }
  catch { self.error = error.localizedDescription }
 }
 var body: some View {
  Group {
   if let preferences {
    ForEach(PageFontKey.allCases) { key in
     Stepper(value: Binding(get: { preferences[key] }, set: { set(key, $0) }), in: key.range) {
      LabeledContent(key.title, value: key == .minimumFontSize && preferences[key] == 0 ? BrowserUI.string("Без ограничения") : String(preferences[key]))
     }.disabled(preferences.modifiable[key.rawValue] != true)
    }
   }
   Text("Обычный размер используется, когда сайт не задаёт свой. Минимальный размер помогает читать мелкий текст. Настройки относятся к текущему профилю.").font(.caption).foregroundStyle(.secondary)
   Text("Для уже открытых страниц может потребоваться перезагрузка.").font(.caption).foregroundStyle(.secondary)
   Button("Перезагрузить текущую страницу") { model.action(2) }.disabled(!model.canUsePageTools)
   if !model.extensionsReady { ProgressView().controlSize(.small) }
   if !error.isEmpty { HStack { Text(error).font(.caption).foregroundStyle(.secondary); Spacer(); Button("Повторить") { refresh() } } }
  }
  .task(id: model.profile + String(model.extensionsReady)) { preferences = nil; if model.extensionsReady { refresh() } }
  .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
   if let window = note.object as? NSWindow, window === model.settingsWindow, model.extensionsReady { refresh() }
  }
 }
}
