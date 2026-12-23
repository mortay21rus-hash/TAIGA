import AppKit
import Observation
import SwiftUI

struct BrowserTask: Decodable, Identifiable {
 let id: String
 let type: Int
 let title: String
 let killable: Bool
 let cpu: Double
 let memory: Int64
 let gpuMemory: Int64
 let sharedGPUMemory: Bool
 let tabID: String?
 var category: String {
  switch type { case 1: "Браузер"; case 2: "Графика"; case 4: "Служебный процесс"; case 5: "Страница"; case 6: "Расширение"; case 10, 11, 12: "Фоновая задача"; default: "Процесс" }
 }
 static func bytes(_ value: Int64) -> String { value < 0 ? "-" : value.formatted(.byteCount(style: .memory, spellsOutZero: false)) }
}

@MainActor @Observable final class TaskManagerState {
 var tasks: [BrowserTask] = []
 var selected: String?
 var error = ""
 @ObservationIgnored private var timer: Timer?
 var current: BrowserTask? { tasks.first { $0.id == selected } }
 func start() {
  stop(); tasks = []; error = ""
  guard TAEngineStartTaskMonitor() else { error = "Диспетчер задач пока недоступен"; return }
  refresh()
  timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
 }
 func stop() { timer?.invalidate(); timer = nil; TAEngineStopTaskMonitor() }
 func refresh() {
  guard let value = TAEngineCopyTasks() else { return }
  defer { free(value) }
  do { tasks = try JSONDecoder().decode([BrowserTask].self, from: Data(String(cString: value).utf8)); if !tasks.contains(where: { $0.id == selected }) { selected = nil } }
  catch { self.error = error.localizedDescription }
 }
 @discardableResult func endTask(_ id: String) -> Bool {
  guard let task = tasks.first(where: { $0.id == id }), task.killable else { return false }
  let ended = TAEngineEndTask(task.id)
  error = ended ? "" : "Процесс уже завершён или недоступен"
  refresh()
  return ended
 }
}

@MainActor final class TaskManagerController: NSObject, NSWindowDelegate {
 let state = TaskManagerState()
 private weak var model: BrowserModel?
 private(set) var window: NSWindow?
 init(model: BrowserModel) { self.model = model }
 func show() {
  guard let model else { return }
  if window == nil {
   let panel = NSWindow.browserPanel(title: "Диспетчер задач TAIGA", size: .init(width: 920, height: 590), on: model.coordinator?.window.screen)
   panel.identifier = .init("taiga.task-manager")
   panel.minSize = NSSize(width: 650, height: 380)
   panel.delegate = self
   panel.contentView = NSHostingView(rootView: TaskManagerView(state: state, model: model))
   window = panel
  }
  if window?.isVisible != true { state.start() }
  window?.appearance = model.coordinator?.window.appearance; window?.showBrowserPanel()
 }
 func close() { window?.close(); state.stop() }
 func windowWillClose(_ notification: Notification) { state.stop() }
 func snapshot() throws -> Any {
  guard let data = TAEngineCopyTasks() else { return ["monitoring": false, "tasks": []] as [String: Any] }
  defer { free(data) }
  return ["monitoring": true, "tasks": try JSONSerialization.jsonObject(with: Data(String(cString: data).utf8))]
 }
}

private struct TaskManagerView: View {
 @Bindable var state: TaskManagerState
 @Bindable var model: BrowserModel
 @State private var sort = [KeyPathComparator(\BrowserTask.cpu, order: .reverse)]
 @State private var query = ""
 @State private var confirmEnd = false
 @State private var endingTask: String?
 @State private var endingTitle = ""
 private var rows: [BrowserTask] { state.tasks.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.category.localizedCaseInsensitiveContains(query) }.sorted(using: sort) }
 var body: some View {
  let results = rows
  VStack(spacing: 16) {
   HStack(spacing: 12) {
    PanelHeading(title: "Диспетчер задач", symbol: "waveform.path.ecg", color: .teal)
    Text("\(results.count) из \(state.tasks.count)").monospacedDigit().foregroundStyle(.secondary)
    Spacer(minLength: 0)
    PanelSearchField(title: "Найти процесс", text: $query).frame(maxWidth: 260)
     .accessibilityIdentifier("tasks.search")
   }
   Table(results, selection: $state.selected, sortOrder: $sort) {
    TableColumn("Задача", value: \.title) { task in VStack(alignment: .leading, spacing: 3) { Text(task.title).fontWeight(.medium).lineLimit(1); Text(BrowserUI.string(task.category)).font(.caption).foregroundStyle(.secondary) } }.width(min: 220, ideal: 350)
    TableColumn("CPU", value: \.cpu) { task in Text(task.cpu.formatted(.number.precision(.fractionLength(1))) + "%").monospacedDigit() }.width(80)
    TableColumn("Память", value: \.memory) { task in Text(BrowserTask.bytes(task.memory)).monospacedDigit() }.width(110)
    TableColumn("GPU", value: \.gpuMemory) { task in Text(BrowserTask.bytes(task.gpuMemory)).monospacedDigit() }.width(110)
   }
   .scrollContentBackground(.hidden)
   .clipShape(.rect(cornerRadius: 20)).panelSurface(radius: 20)
   HStack {
    VStack(alignment: .leading, spacing: 4) {
     Text(state.error.isEmpty ? "Несколько задач могут использовать память одного процесса." : state.error).font(.caption).foregroundStyle(state.error.isEmpty ? Color.secondary : Color.red)
     Text("100% CPU соответствует одному ядру.").font(.caption).foregroundStyle(.secondary)
    }
    Spacer()
    Button("Открыть вкладку") { if let id = state.current?.tabID { model.select(id); model.coordinator?.window.makeKeyAndOrderFront(nil) } }.disabled(state.current?.tabID.flatMap { id in model.tabs.first { $0.id == id } } == nil)
    Button("Завершить процесс", role: .destructive) { endingTask = state.current?.id; endingTitle = String((state.current?.title ?? "").prefix(120)); confirmEnd = true }.disabled(state.current?.killable != true)
   }.buttonStyle(.glass).padding(.horizontal, 5)
  }
  .panelWindowContent()
  .confirmationDialog("Завершить выбранный процесс?", isPresented: $confirmEnd, titleVisibility: .visible) {
   Button("Завершить процесс", role: .destructive) { if let id = endingTask { state.endTask(id) } }
   Button("Отмена", role: .cancel) {}
  } message: { Text("\(endingTitle)\nЕсли процесс обслуживает несколько вкладок, они будут остановлены вместе. Несохранённый ввод может быть потерян.") }
 }
}
