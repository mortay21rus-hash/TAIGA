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
 static func bytes(_ value: Int64) -> String { value < 0 ? "-" : ByteCountFormatter.string(fromByteCount: value, countStyle: .memory) }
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
   let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 520), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
   panel.title = "Диспетчер задач TAIGA"; panel.identifier = .init("taiga.task-manager")
   panel.minSize = NSSize(width: 650, height: 380); panel.isReleasedWhenClosed = false; panel.delegate = self
   panel.contentView = NSHostingView(rootView: TaskManagerView(state: state, model: model)); panel.center(); window = panel
  }
  if window?.isVisible != true { state.start() }
  window?.appearance = model.coordinator?.window.appearance; window?.makeKeyAndOrderFront(nil)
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
  VStack(spacing: 0) {
   HStack { TextField("Найти процесс", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 320); Spacer(); Text("Задач: \(state.tasks.count)").font(.callout).foregroundStyle(.secondary) }.padding(14)
   Table(rows, selection: $state.selected, sortOrder: $sort) {
    TableColumn("Задача", value: \.title) { task in VStack(alignment: .leading, spacing: 3) { Text(task.title).lineLimit(1); Text(task.category).font(.caption).foregroundStyle(.secondary) } }.width(min: 220, ideal: 350)
    TableColumn("CPU", value: \.cpu) { task in Text(task.cpu.formatted(.number.precision(.fractionLength(1))) + "%").monospacedDigit() }.width(80)
    TableColumn("Память", value: \.memory) { task in Text(BrowserTask.bytes(task.memory)).monospacedDigit() }.width(110)
    TableColumn("GPU", value: \.gpuMemory) { task in Text(BrowserTask.bytes(task.gpuMemory)).monospacedDigit() }.width(110)
   }
   Divider()
   HStack {
    VStack(alignment: .leading, spacing: 4) {
     Text(state.error.isEmpty ? "Несколько задач могут использовать память одного процесса." : state.error).font(.caption).foregroundStyle(state.error.isEmpty ? Color.secondary : Color.red)
     Text("100% CPU соответствует одному ядру.").font(.caption).foregroundStyle(.secondary)
    }
    Spacer()
    Button("Открыть вкладку") { if let id = state.current?.tabID { model.select(id); model.coordinator?.window.makeKeyAndOrderFront(nil) } }.disabled(state.current?.tabID.flatMap { id in model.tabs.first { $0.id == id } } == nil)
    Button("Завершить процесс", role: .destructive) { endingTask = state.current?.id; endingTitle = String((state.current?.title ?? "").prefix(120)); confirmEnd = true }.disabled(state.current?.killable != true)
   }.padding(14)
  }
  .confirmationDialog("Завершить выбранный процесс?", isPresented: $confirmEnd, titleVisibility: .visible) {
   Button("Завершить процесс", role: .destructive) { if let id = endingTask { state.endTask(id) } }
   Button("Отмена", role: .cancel) {}
  } message: { Text("\(endingTitle)\nЕсли процесс обслуживает несколько вкладок, они будут остановлены вместе. Несохранённый ввод может быть потерян.") }
 }
}
