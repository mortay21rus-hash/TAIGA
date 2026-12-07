import SwiftUI

struct ExtensionsView: View {
 @Environment(\.dismiss) private var dismiss
 @Bindable var model: BrowserModel
 let invoke: (String) -> Void
 @State private var error = ""
 @State private var loading = true
 var body: some View {
  VStack(alignment: .leading, spacing: 12) {
   Text("Расширения").font(.headline)
   if loading { ProgressView().controlSize(.small) }
   else if !model.engine.usesPersistentExtensions { Text("Открой менеджер, чтобы настроить расширения.").font(.callout).foregroundStyle(.secondary) }
   else {
    ScrollView {
     LazyVStack(alignment: .leading, spacing: 4) {
      ForEach(model.installedExtensions.filter(\.enabled), id: \.id) { item in
       Button { invoke(item.id) } label: {
        HStack(spacing: 10) { Image(systemName: "puzzlepiece.extension").frame(width: 20); Text(item.name).lineLimit(2); Spacer(minLength: 0) }.padding(.vertical, 7).contentShape(.rect)
       }.buttonStyle(.plain)
      }
     }
    }.frame(maxHeight: 330)
   }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary) }
   Divider()
   Button("Управление расширениями…") { dismiss(); model.newTab(BrowserAddress.extensionManager) }
  }.padding(16).frame(width: 330)
  .task { do { try await model.refreshInstalledExtensions() } catch { self.error = error.localizedDescription }; loading = false }
 }
}
