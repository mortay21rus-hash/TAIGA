import Foundation

@main struct MemoryFrameContextsTests {
 static func main() {
  func check(_ value: @autoclosure () -> Bool, _ name: String) {
   precondition(value(), name); print("PASS \(name)")
  }
  var state = MemoryFrameContexts()
  func created(_ frame: String, _ id: Any, session: String? = nil, main: Any = true) {
   state.receive("Runtime.executionContextCreated", parameters: ["context": ["id": id, "auxData": ["frameId": frame, "isDefault": main]]], sessionID: session)
  }
  created("main", 7)
  check(state.contextID(frame: "main", sessionID: nil) == 7, "default page realm is available for activity checks")
  created("main", 8, main: false)
  check(state.contextID(frame: "main", sessionID: nil) == 7, "isolated worlds cannot replace the real page realm")
  created("child", 7, session: "oop")
  check(state.contextID(frame: "child", sessionID: "oop") == 7 && state.contextID(frame: "child", sessionID: nil) == nil,
        "equal context numbers in different sessions cannot cross frame ownership")
  created("main", 9)
  state.receive("Runtime.executionContextDestroyed", parameters: ["executionContextId": 7], sessionID: nil)
  check(state.contextID(frame: "main", sessionID: nil) == 9, "late destruction cannot erase a newer frame realm")
  state.receive("Runtime.executionContextsCleared", parameters: [:], sessionID: nil)
  check(state.contextID(frame: "main", sessionID: nil) == nil && state.contextID(frame: "child", sessionID: "oop") == 7,
        "context clearing stays inside the owning protocol session")
  state.receive("Target.detachedFromTarget", parameters: ["sessionId": "oop"], sessionID: nil)
  check(state.contextID(frame: "child", sessionID: "oop") == nil, "detaching a child removes its stale execution realm")
  for malformed: Any in [true, 2.5, 0, -3, "7"] {
   created("main", 7); created("main", malformed)
   check(state.contextID(frame: "main", sessionID: nil) == nil, "invalid context identifiers invalidate stale frame metadata")
  }
  created("main", 7); created("main", 8, main: 1)
  check(state.contextID(frame: "main", sessionID: nil) == nil, "numeric true cannot impersonate the default-world boolean")
  created("main", 7)
  state.receive("Runtime.executionContextCreated", parameters: ["context": ["id": 99, "auxData": ["isDefault": true]]], sessionID: "worker")
  check(state.contextID(frame: "main", sessionID: nil) == 7, "unrelated worker contexts do not poison page activity metadata")
  for n in 0..<257 { created("frame-\(n)", n + 1) }
  check(state.contextID(frame: "frame-0", sessionID: nil) == nil, "excessive context metadata fails closed")
  state.receive("Runtime.executionContextsCleared", parameters: [:], sessionID: nil)
  created("fresh", 31)
  check(state.contextID(frame: "fresh", sessionID: nil) == 31, "a fresh bounded context generation can recover after clearing")
  let valid: [String: Any] = ["ready": true, "proof": "owned-proof", "rootFrame": "root",
                            "frames": [["id": "root"], ["id": "child", "parent": "root"]]]
  let snapshot = MemoryFrameSnapshot(valid)
  check(snapshot?.root == "root" && snapshot?.frames.count == 2 && snapshot?.proof == "owned-proof",
        "the authoritative rooted frame set is available for inspection")
  check(snapshot?.freezeOnly == false, "older frame snapshots retain their discard-capable contract")
  var retaining = valid; retaining["freezeOnly"] = true
  check(MemoryFrameSnapshot(retaining)?.freezeOnly == true, "a freeze-only frame set keeps its native restriction")
  var broken = valid; broken["ready"] = 1
  check(MemoryFrameSnapshot(broken) == nil, "numeric ready cannot authorize a native frame set")
  for malformed: Any in [1, "true", NSNull(), [true]] {
   broken = valid; broken["freezeOnly"] = malformed
   check(MemoryFrameSnapshot(broken) == nil, "malformed frame lease mode cannot grant memory authority")
  }
  broken = valid; broken["proof"] = ""
  check(MemoryFrameSnapshot(broken) == nil, "an empty native proof cannot authorize memory release")
  broken = valid; broken["frames"] = [["id": "root"], ["id": "root", "parent": "root"]]
  check(MemoryFrameSnapshot(broken) == nil, "duplicate frame identities cannot hide an uninspected document")
  broken = valid; broken["frames"] = [["id": "root"], ["id": "child", "parent": "foreign"]]
  check(MemoryFrameSnapshot(broken) == nil, "a frame from an unrelated parent tree is rejected")
  broken = valid; broken["frames"] = [["id": "root"], ["id": "a", "parent": "b"], ["id": "b", "parent": "a"]]
  check(MemoryFrameSnapshot(broken) == nil, "cyclic frame relationships cannot complete an activity check")
  broken = valid; broken["frames"] = [["id": "root", "parent": "child"], ["id": "child", "parent": "root"]]
  check(MemoryFrameSnapshot(broken) == nil, "the root cannot borrow a child as its own parent")
  broken = valid; broken["frames"] = [["id": "root"]] + (0..<32).map { ["id": "child-\($0)", "parent": "root"] }
  check(MemoryFrameSnapshot(broken) == nil, "a native tree over the thirty-two-frame limit stays protected")
 }
}
