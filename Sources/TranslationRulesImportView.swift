import SwiftUI

struct TranslationRulesImportButton: View {
 let model: BrowserModel
 @State private var importing = false
 @State private var note: String?

 var body: some View {
  Button("Импортировать исключения из файла…") {
   model.chooseImportSource("Выберите файл Preferences с исключениями автоперевода.") { source in
    importRules(from: source)
   }
  }
  .disabled(importing || model.closing || model.isTransitioning || AppConfiguration.isPrivate)
  if importing { ProgressView().controlSize(.small).accessibilityLabel("Импорт исключений автоперевода") }
  if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
 }

 private func importRules(from source: URL) {
  importing = true; note = nil
  Task {
   defer { importing = false }
   do {
    let preview = try await model.previewTranslationRules(source)
    let added = try await model.commitTranslationRulesImport(preview)
    let message = added > 0 ? "Исключения добавлены." : "Подходящих новых исключений нет."
    note = preview.skipped > 0 ? "\(message) Пропущено \(preview.skipped)." : message
   } catch { note = error.localizedDescription }
  }
 }
}
