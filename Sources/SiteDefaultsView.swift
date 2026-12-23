import AppKit
import SwiftUI

enum SiteDefaultValue: String, Decodable, CaseIterable, Sendable {
 case allow, block, ask, `default`
 var title: String { BrowserUI.string(sourceTitle) }
 private var sourceTitle: String {
  switch self { case .allow: "Разрешить"; case .block: "Блокировать"; case .ask: "Спрашивать"; case .default: "По умолчанию" }
 }
}

enum SiteDefaultKey: String, CaseIterable, Identifiable, Sendable {
 case camera, microphone, notifications, javascript, images, popups, sound, automaticDownloads
 var id: Self { self }
 var permission: Bool { [.camera, .microphone, .notifications, .automaticDownloads].contains(self) }
 var choices: [SiteDefaultValue] { permission ? [.ask, .block, .default] : [.allow, .block, .default] }
 var title: String { BrowserUI.string(sourceTitle) }
 private var sourceTitle: String {
  switch self {
  case .camera: "Камера"
  case .microphone: "Микрофон"
  case .notifications: "Уведомления"
  case .javascript: "JavaScript"
  case .images: "Изображения"
  case .popups: "Всплывающие окна"
  case .sound: "Звук"
  case .automaticDownloads: "Несколько файлов подряд"
  }
 }
}

extension BrowserModel {
 func siteDefaults(key: SiteDefaultKey? = nil, value: SiteDefaultValue? = nil) throws -> [String: SiteDefaultValue] {
  guard engineControlLive, extensionsReady, !isTransitioning, !closing else { throw BrowserFailure(message: "Дождись запуска профиля") }
  if let key {
   guard let value, key.choices.contains(value) else { throw BrowserFailure(message: "Неверное разрешение сайта") }
   guard TAEngineSetContentDefault(profile, key.rawValue, value.rawValue) else {
    throw BrowserFailure(message: "Не удалось изменить правило. Возможно, им управляет политика или расширение.")
   }
  } else if value != nil { throw BrowserFailure(message: "Выбери настройку сайта") }
  guard let pointer = TAEngineCopyContentDefaults(profile) else { throw BrowserFailure(message: "Настройки сайтов недоступны") }
  defer { free(pointer) }
  return try JSONDecoder().decode([String: SiteDefaultValue].self, from: Data(String(cString: pointer).utf8))
 }
}

@MainActor struct SiteDefaultsView: View {
 @Bindable var model: BrowserModel
 @State private var values: [String: SiteDefaultValue] = [:]
 @State private var error = ""
 private func refresh() {
  do { values = try model.siteDefaults(); error = "" }
  catch { self.error = error.localizedDescription }
 }
 private func set(_ key: SiteDefaultKey, _ value: SiteDefaultValue) {
  do { values = try model.siteDefaults(key: key, value: value); error = "" }
  catch { self.error = error.localizedDescription }
 }
 var body: some View {
  Group {
   ForEach(SiteDefaultKey.allCases) { key in
    if let value = values[key.rawValue] {
     Picker(key.title, selection: Binding(get: { value }, set: { set(key, $0) })) {
      ForEach(key.choices, id: \.self) { choice in Text(choice.title).tag(choice) }
      if !key.choices.contains(value) { Text("\(value.title) сейчас").tag(value) }
     }
    }
   }
   Text("Правила действуют для новых запросов сайтов текущего профиля. Индивидуальные исключения можно изменить ниже. Для уже открытой страницы может потребоваться перезагрузка.").font(.caption).foregroundStyle(.secondary)
   if !model.extensionsReady { ProgressView().controlSize(.small) }
   if !error.isEmpty { HStack { Text(error).font(.caption).foregroundStyle(.secondary); Spacer(); Button("Повторить") { refresh() } } }
  }
  .task(id: model.profile + String(model.extensionsReady)) { values = [:]; if model.extensionsReady { refresh() } }
  .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
   if let window = note.object as? NSWindow, window === model.settingsWindow, model.extensionsReady { refresh() }
  }
 }
}
