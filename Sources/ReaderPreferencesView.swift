import SwiftUI

@MainActor struct ReaderPreferencesControls: View {
 @Bindable var model: BrowserModel
 @State private var value = ReaderPreferences()
 @State private var error = ""
 private func set<T>(_ key: WritableKeyPath<ReaderPreferences, T>, _ item: T) {
  var next = value; next[keyPath: key] = item
  do { try model.saveReaderPreferences(next); value = next; error = "" }
  catch { self.error = error.localizedDescription }
 }
 private func binding<T>(_ key: WritableKeyPath<ReaderPreferences, T>) -> Binding<T> { Binding(get: { value[keyPath: key] }, set: { set(key, $0) }) }
 var body: some View {
  Group {
   Picker("Фон", selection: binding(\.paper)) {
    Text("Как в браузере").tag(ReaderPreferences.Paper.automatic)
    Text("Светлый").tag(ReaderPreferences.Paper.light)
    Text("Бумага").tag(ReaderPreferences.Paper.sepia)
    Text("Тёмный").tag(ReaderPreferences.Paper.dark)
   }
   Picker("Шрифт", selection: binding(\.typeface)) {
    Text("Системный Apple").tag(ReaderPreferences.Typeface.system)
    Text("С засечками").tag(ReaderPreferences.Typeface.serif)
   }
   Stepper("Размер текста: \(value.fontSize)", value: binding(\.fontSize), in: 14...32)
   Picker("Ширина текста", selection: binding(\.width)) {
    Text("Узкая").tag(600); Text("Обычная").tag(800); Text("Широкая").tag(1000)
   }
   Stepper("Межстрочный интервал: \(value.lineHeight, format: .number.precision(.fractionLength(1)))", value: binding(\.lineHeight), in: 1.3...2.2, step: 0.1)
   if AppConfiguration.isPrivate { Text("В инкогнито оформление хранится только пока открыто окно.").font(.caption).foregroundStyle(.secondary) }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary) }
  }.task(id: model.profile) {
   do { value = try model.readerPreferences(); error = "" }
   catch { self.error = error.localizedDescription }
  }
 }
}

struct ReaderPreferencesPopover: View {
 @Bindable var model: BrowserModel
 @Environment(\.dismiss) private var dismiss
 var body: some View {
  VStack(alignment: .leading, spacing: 0) {
   PanelHeading(title: "Режим чтения", symbol: "book.fill", color: .teal, compact: true).padding([.top, .horizontal], 20)
   Form { ReaderPreferencesControls(model: model) }.formStyle(.grouped).scrollContentBackground(.hidden)
   Button("Включить / выключить") { dismiss(); model.toggleReader() }.buttonStyle(.borderedProminent).padding([.bottom, .horizontal], 20)
  }.frame(width: 390, height: 370).panelBackground()
 }
}
