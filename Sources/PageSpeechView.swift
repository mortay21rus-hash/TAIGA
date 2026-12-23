import SwiftUI

struct PageSpeechView: View {
 @Bindable var controller: PageSpeechController
 var body: some View {
  VStack(alignment: .leading, spacing: 16) {
   PanelHeading(title: "Озвучивание страницы", symbol: "speaker.wave.2.fill", color: .purple, compact: true)
   if controller.state == .preparing { HStack { ProgressView().controlSize(.small); Text("Подготавливаем текст…") } }
   else {
    if !controller.title.isEmpty { Text(controller.title).font(.callout).lineLimit(2) }
    if !controller.voiceName.isEmpty { Text("Голос macOS: \(controller.voiceName)").font(.caption).foregroundStyle(.secondary) }
    if !controller.error.isEmpty { Text(controller.error).font(.callout).foregroundStyle(.secondary) }
    if controller.hasText {
     ProgressView(value: controller.progress)
     Picker("Скорость", selection: $controller.rate) {
      Text("0,8×").tag(0.8); Text("1×").tag(1.0); Text("1,2×").tag(1.2); Text("1,5×").tag(1.5)
     }.pickerStyle(.segmented).disabled(controller.playing)
    }
    HStack {
     if controller.state == .speaking { Button("Пауза", systemImage: "pause.fill") { controller.pause() } }
     else if controller.state == .paused { Button("Продолжить", systemImage: "play.fill") { controller.resume() } }
     else if controller.hasText { Button("Воспроизвести", systemImage: "play.fill") { do { try controller.start() } catch { controller.error = error.localizedDescription } } }
     else { Button("Подготовить текст") { Task { try? await controller.prepare() } } }
     Spacer()
     Button("Остановить", systemImage: "stop.fill") { controller.stop() }.disabled(!controller.hasText)
    }
   }
   Text("Озвучивается выделенный фрагмент или текст статьи. При смене страницы чтение останавливается.").font(.caption).foregroundStyle(.secondary)
  }.padding(20).frame(width: 350).panelBackground().task { try? await controller.prepare() }
 }
}
