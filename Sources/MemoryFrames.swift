import Foundation
import CoreFoundation

struct MemoryFrameContexts {
 private struct Key: Hashable { let frame: String; let session: String? }
 private var contexts: [Key: Int] = [:]
 private var exhausted = false
 private func identifier(_ value: Any?) -> Int? {
  guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
   let id = Int(exactly: number.doubleValue), id > 0 else { return nil }
  return id
 }
 mutating func receive(_ method: String, parameters: [String: Any], sessionID: String?) {
  if let sessionID, sessionID.isEmpty || sessionID.utf8.count > 1024 { return }
  switch method {
  case "Runtime.executionContextCreated":
   guard let description = parameters["context"] as? [String: Any],
    let data = description["auxData"] as? [String: Any],
    let frame = data["frameId"] as? String, !frame.isEmpty, frame.utf8.count <= 1024 else { return }
   let key = Key(frame: frame, session: sessionID)
   guard let flag = data["isDefault"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
    contexts.removeValue(forKey: key); return
   }
   guard flag.boolValue else { return }
   guard let id = identifier(description["id"]) else { contexts.removeValue(forKey: key); return }
   guard !exhausted else { return }
   guard contexts[key] != nil || contexts.count < 256 else {
    contexts.removeAll(); exhausted = true; return
   }
   contexts = contexts.filter { $0.key.session != sessionID || $0.value != id || $0.key == key }
   contexts[key] = id
  case "Runtime.executionContextDestroyed":
   let id = identifier(parameters["executionContextId"])
   contexts = contexts.filter { $0.key.session != sessionID || (id != nil && $0.value != id) }
  case "Runtime.executionContextsCleared":
   if exhausted && sessionID == nil { contexts.removeAll(); exhausted = false }
   else { contexts = contexts.filter { $0.key.session != sessionID } }
  case "Target.detachedFromTarget":
   if let child = parameters["sessionId"] as? String { contexts = contexts.filter { $0.key.session != child } }
  default: break
  }
 }
 func contextID(frame: String, sessionID: String?) -> Int? {
  exhausted ? nil : contexts[Key(frame: frame, session: sessionID)]
 }
}

struct MemoryDOMSnapshot: Sendable {
 let closedShadowRoots: [Int]
 init?(_ value: [String: Any], document: Int, nodeLimit: Int = 20000) {
  func integer(_ value: Any?, zero: Bool = false) -> Int? {
   guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
    let result = Int(exactly: number.doubleValue), zero ? result >= 0 : result > 0 else { return nil }
   return result
  }
  guard document > 0, (1...20000).contains(nodeLimit), let root = value["node"] as? [String: Any],
   integer(root["backendNodeId"]) == document, integer(root["nodeType"]) == 9 else { return nil }
  var pending = [root], visited: Set<Int> = [], closed: [Int] = []
  while let node = pending.popLast() {
   guard visited.count < nodeLimit, let id = integer(node["backendNodeId"]), visited.insert(id).inserted,
    let type = integer(node["nodeType"]), (1...12).contains(type), type != 9 || id == document else { return nil }
   if let raw = node["shadowRootType"] {
    guard type == 11, let kind = raw as? String, ["closed", "open", "user-agent"].contains(kind) else { return nil }
    if kind == "closed" {
     guard type == 11, closed.count < 32 else { return nil }
     closed.append(id)
    }
    // Native control internals are covered by the containing control; they
    // cannot host the page's editable author components.
    if kind == "user-agent" { continue }
   }
   var children: [[String: Any]] = []
   if let raw = node["children"] {
    guard let rows = raw as? [[String: Any]] else { return nil }
    children = rows
   }
   if [1, 9, 11].contains(type) {
    guard let count = integer(node["childNodeCount"], zero: true), count == children.count else { return nil }
   } else if !children.isEmpty { return nil }
   pending.append(contentsOf: children)
   if let raw = node["shadowRoots"] {
    guard let rows = raw as? [[String: Any]] else { return nil }
    pending.append(contentsOf: rows)
   }
   if let raw = node["contentDocument"] {
    guard let child = raw as? [String: Any], integer(child["nodeType"]) == 9,
     integer(child["backendNodeId"]) != nil else { return nil }
    // Every authoritative frame is inspected in its own validated realm.
    // Resolving a child's roots in the parent world would mix documents.
   }
   // Template content is inert, and pseudo-elements are generated browser
   // DOM. The inspector describes both at depth zero even for pierced trees.
   if node["importedDocument"] != nil { return nil }
  }
  closedShadowRoots = closed
 }
}

struct MemoryFrameSnapshot: Sendable {
 struct Frame: Hashable, Sendable { let id: String; let parent: String? }
 let proof: String
 let root: String
 let frames: [Frame]
 let freezeOnly: Bool
 init?(_ value: [String: Any]) {
  guard let ready = value["ready"] as? NSNumber, CFGetTypeID(ready) == CFBooleanGetTypeID(), ready.boolValue,
   let proof = value["proof"] as? String, !proof.isEmpty, proof.utf8.count <= 128,
   let root = value["rootFrame"] as? String, !root.isEmpty,
   let rows = value["frames"] as? [[String: Any]], (1...32).contains(rows.count) else { return nil }
  var freezeOnly = false
  if let raw = value["freezeOnly"] {
   guard let mode = raw as? NSNumber, CFGetTypeID(mode) == CFBooleanGetTypeID() else { return nil }
   freezeOnly = mode.boolValue
  }
  var frames: [Frame] = []
  for row in rows {
   guard let id = row["id"] as? String, !id.isEmpty, id.utf8.count <= 1024,
    row["parent"] == nil || row["parent"] is String else { return nil }
   frames.append(.init(id: id, parent: row["parent"] as? String))
  }
  let ids = Set(frames.map(\.id))
  guard ids.count == frames.count, ids.contains(root),
   frames.first(where: { $0.id == root })?.parent == nil else { return nil }
  let parents = Dictionary(uniqueKeysWithValues: frames.map { ($0.id, $0.parent) })
  for frame in frames where frame.id != root {
   var current = frame.id, visited: Set<String> = []
   while current != root {
    guard visited.insert(current).inserted, let entry = parents[current], let parent = entry,
     ids.contains(parent) else { return nil }
    current = parent
   }
  }
  self.proof = proof; self.root = root; self.frames = frames; self.freezeOnly = freezeOnly
 }
}
