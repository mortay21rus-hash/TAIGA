import SwiftUI

struct AddressShortcutSettings: View {
 let model: BrowserModel
 @State private var importing = false
 @State private var confirmRemoval = false
 @State private var removalProfile = ""
 @State private var message = ""

 var body: some View {
  Section("Сохранённые подсказки") {
   LabeledContent("В этом профиле", value: model.addressShortcuts.count.formatted())
   if FileManager.default.fileExists(atPath: AddressShortcutStore.yandexSource.path) {
    Button("Перенести из Яндекса") {
     importing = true
     message = ""
     Task {
      defer { importing = false }
      do {
       let result = try await model.importAddressShortcuts(from: AddressShortcutStore.yandexSource)
       let added = result["added", default: 0]
       message = added == 0 ? "Все доступные подсказки уже перенесены." : "Добавлено подсказок: \(added.formatted())"
      } catch is CancellationError {
      } catch { message = error.localizedDescription }
     }
    }
    .disabled(importing)
   }
   if !model.addressShortcuts.isEmpty {
    Button("Удалить сохранённые подсказки…", role: .destructive) {
     removalProfile = model.profile
     confirmRemoval = true
    }
     .disabled(importing)
   }
   if importing { ProgressView().controlSize(.small) }
   if !message.isEmpty { Text(message).font(.callout) }
  }
  .alert("Удалить сохранённые подсказки?", isPresented: $confirmRemoval) {
   Button("Удалить", role: .destructive) {
    guard removalProfile == model.profile else { return }
    do { try model.clearAddressShortcuts(); message = "" }
    catch { message = error.localizedDescription }
   }
   Button("Отмена", role: .cancel) {}
  } message: {
   Text("Подсказки удалятся из профиля «\(model.profileTitle)».")
  }
  .onChange(of: model.profile) {
   confirmRemoval = false
   message = ""
  }
 }
}
