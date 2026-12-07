import SwiftUI

struct TranslationRulesImportButton: View {
 let model: BrowserModel
 @State private var importing = false
 @State private var note: String?

 var body: some View {
  Button("Перенести исключения из Яндекса") {
   importing = true; note = nil
   Task {
    defer { importing = false }
    do {
     let preview = try await model.previewTranslationRules()
     let added = try await model.commitTranslationRulesImport(preview)
     let message = added > 0 ? "Перенос завершён." : "Подходящих новых исключений нет."
     note = preview.skipped > 0 ? "\(message) Пропущено \(preview.skipped)." : message
    } catch { note = error.localizedDescription }
   }
  }
  .disabled(importing || model.closing || model.isTransitioning || AppConfiguration.isPrivate)
  if importing { ProgressView().controlSize(.small).accessibilityLabel("Перенос исключений автоперевода") }
  if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
 }
}
