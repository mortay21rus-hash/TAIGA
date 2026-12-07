import Foundation

@main struct MemoryDOMSnapshotTests {
 static func main() {
  func check(_ value: @autoclosure () -> Bool, _ name: String) {
   precondition(value(), name); print("PASS \(name)")
  }
  func node(_ id: Int, _ type: Int = 1, children: [[String: Any]] = []) -> [String: Any] {
   var value: [String: Any] = ["backendNodeId": id, "nodeType": type]
   if [1, 9, 11].contains(type) { value["childNodeCount"] = children.count; value["children"] = children }
   return value
  }
  func document(_ child: [String: Any]) -> [String: Any] {
   ["node": node(1, 9, children: [child])]
  }
  func shadow(_ type: String, id: Int = 3) -> [String: Any] {
   var value = node(id, 11); value["shadowRootType"] = type; return value
  }
  func host(_ root: [String: Any]) -> [String: Any] {
   var value = node(2); value["shadowRoots"] = [root]; return value
  }
  let plain = document(node(2))
  check(MemoryDOMSnapshot(plain, document: 1)?.closedShadowRoots.isEmpty == true,
        "a complete ordinary document remains eligible for memory release")
  check(MemoryDOMSnapshot(document(host(shadow("closed"))), document: 1)?.closedShadowRoots.isEmpty == false,
        "author closed roots are found even on ordinary element hosts")
  check(MemoryDOMSnapshot(document(host(shadow("open"))), document: 1)?.closedShadowRoots.isEmpty == true,
        "open roots remain inspectable by the existing activity probe")
  var userAgent = shadow("user-agent"); userAgent["childNodeCount"] = 4; userAgent.removeValue(forKey: "children")
  check(MemoryDOMSnapshot(document(host(userAgent)), document: 1)?.closedShadowRoots.isEmpty == true,
        "native control internals do not disable ordinary pristine-control unloading")
  var nested = node(4); nested["shadowRoots"] = [shadow("closed", id: 5)]
  var open = shadow("open"); open["childNodeCount"] = 1; open["children"] = [nested]
  check(MemoryDOMSnapshot(document(host(open)), document: 1)?.closedShadowRoots.isEmpty == false,
        "author closed roots nested inside open roots are included")
  var childFrame = node(2); var childHost = node(4); childHost["shadowRoots"] = [shadow("closed", id: 5)]
  childFrame["contentDocument"] = node(3, 9, children: [childHost])
  check(MemoryDOMSnapshot(document(childFrame), document: 1)?.closedShadowRoots == [],
        "child document roots are not resolved in their parent's isolated realm")
  check(MemoryDOMSnapshot(["node": childFrame["contentDocument"]!], document: 3)?.closedShadowRoots == [5],
        "child document roots remain available in their own validated realm")
  var inert = node(2); inert["templateContent"] = ["backendNodeId": 3, "nodeType": 11, "childNodeCount": 2]
  check(MemoryDOMSnapshot(document(inert), document: 1)?.closedShadowRoots.isEmpty == true,
        "inert template fragments are not mistaken for incomplete live DOM")
  var pseudo = node(2); pseudo["pseudoElements"] = [["backendNodeId": 3, "nodeType": 1, "childNodeCount": 2]]
  check(MemoryDOMSnapshot(document(pseudo), document: 1)?.closedShadowRoots.isEmpty == true,
        "generated pseudo-elements do not represent editable author DOM")
  check(MemoryDOMSnapshot(plain, document: 99) == nil, "a foreign document cannot authorize release")
  check(MemoryDOMSnapshot([:], document: 1) == nil, "a missing DOM description fails closed")
  var bad = node(2); bad["backendNodeId"] = true
  check(MemoryDOMSnapshot(document(bad), document: 1) == nil, "a boolean cannot impersonate a backend node identifier")
  check(MemoryDOMSnapshot(document(node(1)), document: 1) == nil, "duplicate native identities fail closed")
  check(MemoryDOMSnapshot(document(host(shadow("unknown"))), document: 1) == nil, "unknown root types fail closed")
  bad = node(2); bad["shadowRootType"] = "user-agent"
  check(MemoryDOMSnapshot(document(bad), document: 1) == nil, "ordinary elements cannot impersonate native shadow roots")
  bad = node(2); bad["shadowRoots"] = ["malformed"]
  check(MemoryDOMSnapshot(document(bad), document: 1) == nil, "malformed shadow descriptions fail closed")
  bad = node(2); bad["childNodeCount"] = 1; bad.removeValue(forKey: "children")
  check(MemoryDOMSnapshot(document(bad), document: 1) == nil, "a truncated live subtree cannot authorize release")
  for malformed: Any in [-1, true, 1.5, "0"] {
   bad = node(2); bad["childNodeCount"] = malformed
   check(MemoryDOMSnapshot(document(bad), document: 1) == nil, "malformed native child counts fail closed")
  }
  check(MemoryDOMSnapshot(plain, document: 1, nodeLimit: 1) == nil, "bounded inspection preserves excessive DOM trees")
  check(MemoryDOMSnapshot(document(node(2, 99)), document: 1) == nil, "unknown native node kinds fail closed")
  check(MemoryDOMSnapshot(["node": node(1)], document: 1) == nil, "the root must describe the owned document")
  let many = (0..<33).map { index in
   var value = node(2 + index * 2); value["shadowRoots"] = [shadow("closed", id: 3 + index * 2)]; return value
  }
  check(MemoryDOMSnapshot(["node": node(1, 9, children: many)], document: 1) == nil,
        "excessive closed component counts remain protected within the preflight budget")
 }
}
