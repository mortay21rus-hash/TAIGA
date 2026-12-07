import Foundation
@main struct MemoryPolicyTests {
 static func main() {
  func check(_ condition: @autoclosure () -> Bool, _ name: String) { precondition(condition(), name); print("PASS \(name)") }
  let instance = BrowserInstance(id: "tab", generation: "one")
  var page = MemoryCandidate(instance: instance, url: "https://example.test/article", lastUsed: Date(timeIntervalSince1970: 1))
  check(TabMemoryPolicy.decision(page, activity: .init(), historyCount: 1) == .unload, "simple inactive single-entry page may unload")
  check(TabMemoryPolicy.decision(page, activity: .init(), historyCount: 2) == .freeze, "multi-entry navigation history stays in its WebContents")
  check(TabMemoryPolicy.decision(page, activity: .init(historyState: true), historyCount: 1) == .freeze, "a single entry with history.state stays in its WebContents")
  check(TabMemoryPolicy.decision(page, activity: .init(retainDocument: true), historyCount: 1) == .freeze,
        "a lifecycle handler cannot fall through to destructive single-entry suspension")
  check(TabMemoryPolicy.decision(page, activity: .init(embedded: true, retainDocument: true, frameProof: "freeze-only"), historyCount: 1) == .freeze,
        "a verified dynamic frame set retains its live document")
  check(TabMemoryPolicy.decision(page, activity: .init(forms: true, retainDocument: true), historyCount: 1) == .protect,
        "document retention cannot override an unsaved form")
  for key in [\MemoryCandidate.selected, \.pinned, \.loading, \.transient, \.standalone, \.capturing, \.downloading] {
   var protected = page; protected[keyPath: key] = true
   check(TabMemoryPolicy.decision(protected, activity: .init(), historyCount: 1) == .protect, "active/pinned/loading/popup/extension/capture/download page is protected")
  }
  for key in [\PageActivity.media, \.forms, \.embedded, \.webAudio, \.beforeUnload] {
   var activity = PageActivity(); activity[keyPath: key] = true
   check(TabMemoryPolicy.decision(page, activity: activity, historyCount: 1) == .protect, "media/form/frame/audio/unload-handler activity is protected")
  }
  let connection = PageActivity(webRTC: true)
  check(TabMemoryPolicy.decision(page, activity: connection, historyCount: 1) == .protect, "open WebRTC connection protects an otherwise simple inactive page from unloading")
  check(TabMemoryPolicy.decision(page, activity: connection, historyCount: 2) == .protect, "open WebRTC connection protects navigation history from freezing")
  page.url = "https://web.telegram.org/a/"
  check(TabMemoryPolicy.decision(page, activity: .init(), historyCount: 1) == .protect, "messengers and call sites are protected conservatively")
  page.url = "chrome://extensions/"
  check(TabMemoryPolicy.decision(page, activity: .init(), historyCount: 1) == .protect, "internal and extension pages never unload")
  page.url = "https://example.test/article"
  var changed = page; changed.instance = .init(id: "tab", generation: "two")
  check(!page.stillMatches(changed), "stale browser generation cannot authorize unloading")
  changed = page; changed.url += "?new"; check(!page.stillMatches(changed), "navigation invalidates activity preflight")
  changed = page; changed.lastUsed = Date(); check(!page.stillMatches(changed), "activation invalidates activity preflight")
  check(TabMemoryPolicy.decision(page, activity: nil, historyCount: 1) == .protect, "missing activity information fails closed")
  check(TabMemoryPolicy.decision(page, activity: .init(embedded: true, frameProof: "owned-proof"), historyCount: 1) == .freeze,
        "a completely inspected frame tree requires retained release rather than destructive suspension")
  check(TabMemoryPolicy.decision(page, activity: .init(frameProof: "owned-proof"), historyCount: 1) == .freeze,
        "an authoritative no-frame proof still requires atomic retained release")
  check(TabMemoryPolicy.decision(page, activity: .init(forms: true, embedded: true, frameProof: "owned-proof"), historyCount: 1) == .protect,
        "a frame proof cannot override an unsaved form")
  check(TabMemoryPolicy.decision(page, activity: .init(webRTC: true, frameProof: "owned-proof"), historyCount: 1) == .protect,
        "a frame proof cannot override a nonclosed connection")
  check(MemoryTrimTrigger.idle.minimumIdle(sleepMinutes: 15) == 900, "ordinary idle trimming uses the chosen delay")
  check(MemoryTrimTrigger.pressure(.warning).minimumIdle(sleepMinutes: 15) == 120 &&
        MemoryTrimTrigger.pressure(.critical).minimumIdle(sleepMinutes: 15) == 30,
        "pressure relief preserves a minimum inactivity window at each severity")
  check(MemoryTrimTrigger.pressure(.critical).minimumIdle(sleepMinutes: 0) == nil &&
        MemoryTrimTrigger.manual.minimumIdle(sleepMinutes: 0) == 0,
        "disabling automatic relief still permits an explicit manual trim")
  let now = ContinuousClock.now
  let revision = UUID()
  let retry = IdleMemoryRecheck(candidate: page, revision: revision, checkedAt: now)
  check(retry.delays(.idle, candidate: page, revision: revision, now: now + .seconds(60)),
        "an unchanged protected page skips the next idle probe")
  check(!retry.delays(.idle, candidate: page, revision: revision, now: now + .seconds(180)),
        "idle rechecks resume after the bounded interval")
  check(!retry.delays(.manual, candidate: page, revision: revision, now: now) &&
        !retry.delays(.pressure(.critical), candidate: page, revision: revision, now: now),
        "manual and memory-pressure checks can bypass the idle interval")
  var usedAgain = page; usedAgain.lastUsed = Date()
  check(!retry.delays(.idle, candidate: page, revision: UUID(), now: now) &&
        !retry.delays(.idle, candidate: usedAgain, revision: revision, now: now),
        "a new document or activation invalidates the idle interval")
  var queue = MemoryPressureQueue()
  queue.enqueue(.warning, at: now)
  queue.enqueue(.critical, at: now)
  queue.enqueue(.warning, at: now)
  check(queue.take(at: now) == .critical && queue.pending == nil, "queued signals coalesce to the highest severity")
  queue.enqueue(.critical, at: now + .seconds(10))
  check(queue.pending == nil, "repeated critical signals are rate limited")
  queue.enqueue(.warning, at: now + .seconds(60))
  check(queue.take(at: now + .seconds(60)) == .warning, "sustained pressure can be handled by a later pass")
  queue.enqueue(.critical, at: now + .seconds(61))
  check(queue.pending == .critical, "escalation can bypass a warning cooldown")
  queue.reset()
  queue.enqueue(.warning, at: now + .seconds(62))
  check(queue.take(at: now + .seconds(62)) == .warning, "return to normal clears queued work and the cooldown")
 }
}
