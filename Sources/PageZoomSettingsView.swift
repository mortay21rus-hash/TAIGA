import AppKit
import SwiftUI

@MainActor struct PageZoomSettingsView: View {
 @Bindable var model: BrowserModel
 @State private var state: SiteZoomState?
 @State private var changing = false
 @State private var error = ""

 private var scope: String { model.profile + "/" + model.engineControlGeneration + "/" + String(model.canReadSiteZoom) }
 private var canChange: Bool { !changing && !model.coreSettingsBusy && model.canReadSiteZoom }

 var body: some View {
  Group {
   if let state {
    Picker("По умолчанию", selection: Binding(get: { state.defaultPercent }, set: { percent in
     Task { await load { try await model.setDefaultSiteZoom(percent) } }
    })) {
     ForEach(SiteZoomState.presets.keys.sorted(), id: \.self) { percent in
      Text("\(percent)%").tag(percent)
     }
     if SiteZoomState.presets[state.defaultPercent] == nil {
      Text("\(state.defaultPercent)%").tag(state.defaultPercent)
     }
    }
    .disabled(!canChange)
    if !state.entries.isEmpty {
     DisclosureGroup("Исключения для сайтов (\(state.entries.count))") {
      if state.entries.count > 8 {
       ScrollView { LazyVStack { exceptionRows(state.entries) } }.frame(height: 216)
      } else { exceptionRows(state.entries) }
     }
    }
   }
   if changing || (state == nil && error.isEmpty) { ProgressView().controlSize(.small) }
   if !error.isEmpty {
    HStack {
     Text(error).font(.caption).foregroundStyle(.secondary)
     Spacer()
     Button("Обновить") { Task { await refresh() } }
    }
   }
  }
  .task(id: scope) {
   state = nil; error = ""
   await refresh()
  }
  .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
   guard let window = note.object as? NSWindow, window === model.settingsWindow else { return }
   Task { await refresh() }
  }
 }

 private func exceptionRows(_ entries: [SiteZoomEntry]) -> some View {
  ForEach(entries) { entry in
   HStack {
    Text(entry.host).lineLimit(1).truncationMode(.middle).help(entry.host)
    Spacer()
    Text("\(entry.percent)%").foregroundStyle(.secondary).monospacedDigit()
    Button {
     Task { await load { try await model.resetSiteZoom(entry.host) } }
    } label: {
     Image(systemName: "arrow.uturn.backward")
    }
    .buttonStyle(.borderless)
    .accessibilityLabel("Сбросить масштаб \(entry.host)")
    .help("Использовать масштаб по умолчанию")
    .disabled(!canChange)
   }
  }
 }

 private func refresh() async {
  await load(requiresIdleWorker: false) { try await model.currentSiteZoom() }
 }

 private func load(requiresIdleWorker: Bool = true, _ action: () async throws -> SiteZoomState) async {
  guard !changing, model.canReadSiteZoom, !requiresIdleWorker || !model.coreSettingsBusy else { return }
  let owner = scope
  changing = true
  defer { changing = false }
  do {
   let updated = try await action()
   guard !Task.isCancelled, scope == owner else { return }
   state = updated; error = ""
  } catch is CancellationError {} catch {
   if scope == owner, !Task.isCancelled { self.error = error.localizedDescription }
  }
 }
}
