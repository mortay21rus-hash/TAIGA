import SwiftUI
import AppKit

struct DownloadsProgressButton: View {
 @Bindable var model: BrowserModel
 private func summary(_ rows: [Download]) -> DownloadProgressSummary {
  .init(rows.filter(\.isActive).map { .init(percent: $0.percent, received: $0.receivedBytes,
                                         total: $0.totalBytes, paused: $0.paused) })
 }
 var body: some View {
  let progress = summary(model.downloads)
  let dock = summary(model.downloadsByProfile.values.flatMap { $0 })
  let blocked = model.threatProtection.lastBlockedDownloadHost != nil
  Button { model.coordinator?.showDownloads() } label: {
   ZStack {
    if progress.count > 0 {
     Circle().stroke(.secondary.opacity(0.18), lineWidth: 2)
     if let percent = progress.percent {
      Circle().trim(from: 0, to: Double(percent) / 100)
       .stroke(progress.isPaused ? Color.secondary : Color.accentColor,
               style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
      VStack(spacing: 0) {
       Image(systemName: progress.isPaused ? "pause.fill" : "arrow.down").font(.system(size: 9, weight: .semibold))
       Text("\(percent)%").font(.system(size: 8, weight: .semibold)).monospacedDigit()
      }
     } else { ProgressView().controlSize(.mini) }
    } else {
     Image(systemName: blocked ? "exclamationmark.shield" : "arrow.down.circle")
      .font(.system(size: 20)).foregroundStyle(blocked ? Color.orange : Color.primary)
    }
   }.frame(width: 28, height: 28).contentShape(.rect)
  }.buttonStyle(.plain)
   .help(progress.count == 0 ? "Загрузки" : "Загрузки: \(progress.badge ?? "")")
   .accessibilityLabel("Загрузки")
   .accessibilityValue(progress.count == 0
    ? (blocked ? "Загрузка заблокирована" : "Нет активных загрузок")
    : "\(progress.count), \(progress.badge ?? "")")
   .onChange(of: dock, initial: true) { _, next in NSApp.dockTile.badgeLabel = next.badge }
 }
}
