import SwiftUI

struct TextToolsSettingsView: View {
 @Bindable var controller: TextEditingController
 var body: some View {
  Section("Действия с выделенным текстом") {
   Toggle("Показывать плашку при выделении текста", isOn: $controller.preferences.enabled)
   if let until = controller.preferences.hiddenUntil, until > Date() {
    Text("Плашка скрыта до \(until.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
    Button("Показывать сейчас") { controller.preferences.hiddenUntil = nil; controller.preferencesChanged() }
   }
   ForEach(controller.preferences.excludedHosts.sorted(), id: \.self) { host in
    HStack { Text(host); Spacer(); Button("Включить") { controller.preferences.excludedHosts.remove(host); controller.preferencesChanged() } }
   }
   Text("Правки и перевод выполняются в фоне через временный чат ChatGPT с твоим входом. Выделение текста само по себе ничего не отправляет.").font(.caption).foregroundStyle(.secondary)
  }.onChange(of: controller.preferences.enabled) { controller.preferencesChanged() }
 }
}
