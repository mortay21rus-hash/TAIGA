import SwiftUI

struct ExtensionsView: View {
 @Environment(\.dismiss) private var dismiss
 @Bindable var model: BrowserModel
 let invoke: (String) -> Void
 @State private var error = ""
 @State private var loading = true
 var body: some View {
  let enabled = model.installedExtensions.filter(\.enabled)
  VStack(alignment: .leading, spacing: 12) {
   PanelHeading(title: "Расширения", symbol: "puzzlepiece.extension.fill", color: .orange, compact: true)
   if loading { ProgressView().controlSize(.small) }
   else if !model.engine.usesPersistentExtensions { Text("Открой менеджер, чтобы настроить расширения.").font(.callout).foregroundStyle(.secondary) }
   else if enabled.isEmpty {
    Text("Нет включённых расширений").foregroundStyle(.secondary)
     .frame(maxWidth: .infinity, alignment: .leading).padding(16).panelSurface(radius: 16)
   } else {
    ScrollView {
     LazyVStack(alignment: .leading, spacing: 4) {
      ForEach(enabled, id: \.id) { item in
       Button { invoke(item.id) } label: {
        HStack(spacing: 10) { Image(systemName: "puzzlepiece.extension").frame(width: 20); Text(item.name).lineLimit(2); Spacer(minLength: 0) }.padding(.vertical, 7).contentShape(.rect)
       }.buttonStyle(.plain)
      }
     }
    }.frame(minHeight: 35, maxHeight: 330).padding(10).panelSurface(radius: 16)
   }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary) }
   Divider()
   Button("Управление расширениями…") { dismiss(); model.newTab(BrowserAddress.extensionManager) }.buttonStyle(.glass)
  }.padding(16).frame(width: 350).panelBackground()
  .task { do { try await model.refreshInstalledExtensions() } catch { self.error = error.localizedDescription }; loading = false }
 }
}
