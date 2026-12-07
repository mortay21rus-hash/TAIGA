import Foundation
@main struct LifecycleTests {
 static func main() {
  func check(_ condition: @autoclosure () -> Bool, _ name: String) { guard condition() else { fatalError(name) }; print("PASS \(name)") }
  let a = BrowserInstance(id: "tab-a", generation: "run-1")
  let b = BrowserInstance(id: "tab-b", generation: "run-2")
  let stale = BrowserInstance(id: "tab-a", generation: "older-run")
  var c = CloseCoordinator()
  check(c.request(a, purpose: .tab), "close intent accepted before engine callback")
  check(!c.request(a, purpose: .tab), "duplicate close is idempotent")
  check(c.cancel(a).purpose == .tab && c.intents.isEmpty, "cancel retains the browser and clears close intent")
  check(c.request(a, purpose: .suspension), "suspension registers a separate close purpose")
  check(c.closed(stale).purpose == nil && c.intents[a] == .suspension, "stale browser callback cannot affect a new generation")
  check(c.closed(a).purpose == .suspension && c.intents.isEmpty, "suspension completion is distinguished from tab removal")
  let start = c.begin(.quit, instances: [a,b,a])
  check(start.next == a && c.operation == .quit, "quit waits for its first browser")
  let second = c.closed(a)
  check(second.next == b && second.completed == nil, "quit processes browsers sequentially")
  let cancelled = c.cancel(b)
  check(cancelled.cancelled == .quit && c.operation == nil && c.intents.isEmpty, "cancelled quit restores an operational coordinator")
  check(c.request(b, purpose: .tab), "normal closing works after quit cancellation")
  _ = c.cancel(b)
  check(c.begin(.profile("work"), instances: [a,b]).next == a, "profile switch first waits for existing browsers")
  _ = c.closed(a)
  check(c.closed(b).completed == .profile("work") && c.operation == nil, "profile switch commits only after every close")
  check(c.begin(.quit, instances: []).completed == .quit, "quit with no web browsers completes immediately")
  _ = c.begin(.quit, instances: [a])
  check(c.include(b), "a late popup joins the active close operation")
  check(!c.include(b), "a late popup is queued only once")
  check(c.closed(a).next == b, "shutdown waits for the late popup")
  check(c.closed(b).completed == .quit, "shutdown finishes after the late popup closes")

  _ = c.begin(.quit, instances: [a,b])
  _ = c.closed(b)
  check(c.closed(a).completed == .quit, "a queued browser closing early cannot leave shutdown waiting for a vanished instance")
  _ = c.request(b, purpose: .tab)
  _ = c.begin(.profile("agent"), instances: [a,b])
  check(c.cancel(b).cancelled == .profile("agent") && c.operation == nil, "cancelling an already-pending queued tab aborts the whole profile transition")

 }
}
