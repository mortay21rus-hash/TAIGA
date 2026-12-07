import Foundation

struct BrowserInstance: Hashable, Sendable {
 let id: String
 let generation: String
}
enum ClosePurpose: Equatable, Sendable { case tab, suspension, transition, switchMiniApp(String, onRight: Bool) }
enum CloseOperation: Equatable, Sendable { case quit, profile(String) }
struct CloseProgress: Equatable, Sendable {
 var purpose: ClosePurpose?
 var next: BrowserInstance?
 var completed: CloseOperation?
 var cancelled: CloseOperation?
}
struct CloseCoordinator {
 private(set) var intents: [BrowserInstance: ClosePurpose] = [:]
 private(set) var operation: CloseOperation?
 private(set) var waiting: BrowserInstance?
 private var queue: [BrowserInstance] = []
 mutating func request(_ instance: BrowserInstance, purpose: ClosePurpose) -> Bool {
  guard intents[instance] == nil else { return false }
  intents[instance] = purpose
  return true
 }
 mutating func begin(_ operation: CloseOperation, instances: [BrowserInstance]) -> CloseProgress {
  guard self.operation == nil else { return .init() }
  self.operation = operation
  var seen = Set<BrowserInstance>()
  queue = instances.filter { seen.insert($0).inserted }
  return advance()
 }
 mutating func closed(_ instance: BrowserInstance) -> CloseProgress {
  let purpose = intents.removeValue(forKey: instance)
  queue.removeAll { $0 == instance }
  guard waiting == instance else { return .init(purpose: purpose) }
  waiting = nil
  var progress = advance(); progress.purpose = purpose
  return progress
 }
 mutating func include(_ instance: BrowserInstance) -> Bool {
  guard operation != nil, waiting != instance, !queue.contains(instance) else { return false }
  queue.append(instance); return true
 }
 mutating func cancel(_ instance: BrowserInstance) -> CloseProgress {
  let purpose = intents.removeValue(forKey: instance)
  guard waiting == instance || queue.contains(instance) else { return .init(purpose: purpose) }
  let cancelled = operation
  operation = nil; waiting = nil; queue = []
  return .init(purpose: purpose, cancelled: cancelled)
 }
 private mutating func advance() -> CloseProgress {
  guard let operation else { return .init() }
  guard !queue.isEmpty else { self.operation = nil; return .init(completed: operation) }
  let next = queue.removeFirst(); waiting = next
  if intents[next] == nil { intents[next] = .transition }
  return .init(next: next)
 }
 mutating func reset() { intents = [:]; operation = nil; waiting = nil; queue = [] }
}
