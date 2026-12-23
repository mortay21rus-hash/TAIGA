import SwiftUI

struct ExtensionPackageControls: View {
 @Bindable var model: BrowserModel
 @State private var choosing = false
 @State private var checkRequest: UUID?
 @State private var updates: ExtensionUpdateSnapshot?
 @State private var updating = false
 @State private var error = ""

 private var canManage: Bool {
  model.engine.features.verifiedPackageInstalls && model.extensionsReady && !model.extensionPackageBusy &&
   !model.extensionsLoading && !model.isTransitioning && !AppConfiguration.isPrivate
 }

 private func check(_ request: UUID) async {
  defer { if checkRequest == request { checkRequest = nil } }
  do {
   let snapshot = try await model.checkExtensionUpdates()
   if checkRequest == request { updates = snapshot }
  } catch is CancellationError { }
  catch { if checkRequest == request { self.error = error.localizedDescription } }
 }

 private func update(_ item: ExtensionUpdateInfo, from snapshot: ExtensionUpdateSnapshot) {
  updating = true
  error = ""
  Task {
   defer { updating = false }
   do {
    try await model.startExtensionUpdate(item.id, from: snapshot)
    updates = nil
    model.settingsWindow?.orderOut(nil)
   } catch is CancellationError { }
   catch { self.error = error.localizedDescription }
  }
 }

 private func versionDescription(_ item: ExtensionUpdateInfo) -> String {
  switch item.state {
  case .available: "\(item.installedVersion) → \(item.storeVersion ?? item.installedVersion)"
  case .current: "\(item.installedVersion) · Актуальная версия"
  case .installedNewer: "\(item.installedVersion) · Новее версии в магазине"
  case .unlisted: "\(item.installedVersion) · Версия магазина недоступна"
  case .failed: "\(item.installedVersion) · Не удалось проверить"
  }
 }

 var body: some View {
  VStack(alignment: .leading, spacing: 8) {
   HStack {
    Button("Проверить обновления") { error = ""; updates = nil; checkRequest = UUID() }
    Button("Установить из Chrome Web Store…") { choosing = true }
   }.disabled(!canManage || checkRequest != nil || updating)
   if checkRequest != nil {
    HStack { ProgressView().controlSize(.small); Text("Проверяю версии…").font(.caption) }
   }
   if let updates {
    if updates.items.isEmpty { Text("В этом профиле нет включённых расширений из магазина.").font(.caption).foregroundStyle(.secondary) }
    ForEach(updates.items) { item in
     HStack {
      VStack(alignment: .leading, spacing: 3) {
       Text(item.name).lineLimit(2)
       Text(versionDescription(item)).font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      if item.state == .available {
       Button("Обновить") { update(item, from: updates) }.disabled(!canManage || updating ||
        (model.extensionPackageJob?.status == .pendingActivation && model.extensionPackageJob?.extensionID == item.id))
      }
     }.padding(.vertical, 3)
    }
   }
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   if let job = model.extensionPackageJob {
    Text("Профиль: \(BrowserModel.profiles.first { $0.0 == job.profile }?.1 ?? job.profile)").font(.caption).foregroundStyle(.secondary)
    switch job.status {
    case .downloading, .permission:
     HStack {
      ProgressView().controlSize(.small)
      Text(job.status == .downloading ? "Скачиваю расширение…" : "Подтверди разрешения в окне установки.").font(.caption)
      Spacer(); Button("Отмена") { model.cancelExtensionPackage() }
     }
    case .succeeded: Label("Расширение установлено: \(job.version)", systemImage: "checkmark.circle").font(.caption)
    case .pendingActivation: Label(job.message, systemImage: "clock").font(.caption).fixedSize(horizontal: false, vertical: true)
    case .failed, .uncertain: Label(job.message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
    case .cancelled: Text(job.message).font(.caption).foregroundStyle(.secondary)
    }
   }
  }
  .springSheet(isPresented: $choosing) { ExtensionPackageSheet(model: model) }
  .task(id: checkRequest) { if let checkRequest { await check(checkRequest) } }
  .onChange(of: model.profile) { choosing = false; checkRequest = nil; updates = nil; error = "" }
 }
}
private struct ExtensionPackageSheet: View {
 @Bindable var model: BrowserModel
 @Environment(\.dismiss) private var dismiss
 @State private var source = ""
 @State private var error = ""
 @State private var dialogID = UUID()
 var body: some View {
  VStack(alignment: .leading, spacing: 14) {
   PanelHeading(title: "Расширение из Chrome Web Store", symbol: "puzzlepiece.extension.fill", color: .orange, compact: true)
   Text("Профиль: \(model.profileTitle)").font(.callout)
   TextField("Ссылка на расширение или его идентификатор", text: $source).textFieldStyle(.roundedBorder)
   Text("После загрузки TAIGA покажет запрос разрешений. Если расширение уже установлено, его данные сохранятся при обновлении.").font(.callout)
   if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
   HStack {
    Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
    Button("Продолжить") {
     do { try model.startExtensionPackage(source); dismiss(); model.settingsWindow?.orderOut(nil) }
     catch { self.error = error.localizedDescription }
    }.disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
   }
  }.padding(24).frame(width: 470).panelBackground()
   .onAppear { model.nativeSheet = (dialogID, { dismiss() }) }
   .onDisappear { if model.nativeSheet?.id == dialogID { model.nativeSheet = nil } }
 }
}
