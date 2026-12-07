import Foundation

extension BrowserModel {
 func startMemoryPressureMonitoring() {
  guard memoryPressureSource == nil else { return }
  let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
  source.setEventHandler { [weak self] in
   MainActor.assumeIsolated {
    guard let self, let event = self.memoryPressureSource?.data else { return }
    self.handleMemoryPressure(event)
   }
  }
  memoryPressureSource = source
  source.activate()
 }

 func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
  if event.contains(.critical) { memoryPressureLevel = .critical }
  else if event.contains(.warning) { memoryPressureLevel = .warning }
  else if event.contains(.normal) {
   memoryPressureLevel = nil
   memoryPressureQueue.reset()
   for tab in tabs { tab.lastPressureInspection = .distantPast }
   for page in miniAppPages.values { page.lastPressureInspection = .distantPast }
  }
  _ = retryMemoryPressureRelief()
 }

 func retryMemoryPressureRelief() -> Bool {
  guard let level = memoryPressureLevel else { return false }
  memoryPressureQueue.enqueue(level)
  scheduleMemoryPressureRelief()
  return memoryPressureScheduled || memoryPressureQueue.pending != nil
 }

 private func scheduleMemoryPressureRelief() {
  guard preferences.sleepMinutes > 0, !closing, !isTransitioning else { memoryPressureQueue.reset(); return }
  guard memoryPressureQueue.pending != nil, !memoryPressureScheduled, !isTrimmingMemory else { return }
  memoryPressureScheduled = true
  Task { [weak self] in
   guard let self else { return }
   self.memoryPressureScheduled = false
   guard self.preferences.sleepMinutes > 0, !self.closing, !self.isTransitioning else { self.memoryPressureQueue.reset(); return }
   guard !self.isTrimmingMemory, let level = self.memoryPressureQueue.take() else { return }
   _ = await self.trimMemory(trigger: .pressure(level))
  }
 }

 func memoryCandidate(_ tab: BrowserTab, miniAppID: String? = nil) -> MemoryCandidate {
  let active = miniAppID.map { $0 == visibleMiniAppID } ?? (tab.id == selected)
  let backgroundService = miniAppID.map { MiniApp.isBackgroundService($0) } ?? false
  let hiddenSince = active && miniAppID == nil && engine.features.allFrameMemoryInspection ? coordinator?.hiddenWindowSince : nil
  return .init(instance: tab.instance, url: tab.url, lastUsed: max(tab.lastUsed, hiddenSince ?? .distantPast),
        selected: active, hiddenSelection: hiddenSince != nil, pinned: tab.pinned || backgroundService,
        loading: tab.loading, transient: tab.transient, standalone: tab.standalone, capturing: tab.capturing,
        downloading: downloads.contains { download in
         guard download.isActive else { return false }
         return downloadOrigins[download.id].map { $0 == tab.instance } ?? true
        })
 }
 func trimMemory(tab target: String? = nil, trigger: MemoryTrimTrigger = .idle, diagnostics: Bool = false) async -> [[String: String]] {
  guard !isTrimmingMemory, !isTransitioning, !closing, trigger.minimumIdle(sleepMinutes: preferences.sleepMinutes) != nil else { return [] }
  isTrimmingMemory = true
  defer { isTrimmingMemory = false; scheduleMemoryPressureRelief() }
  let owner = profile
  let pressure = trigger.pressureLevel
  func canTrim(_ tab: BrowserTab, lastUsed: Date) -> Bool {
   guard !closing, !Task.isCancelled, pressure == nil || memoryPressureLevel != nil,
    tab.controlWake == nil, !callbackOwners.values.contains(tab.instance) else { return false }
   if trigger == .manual { return true }
   guard let delay = trigger.minimumIdle(sleepMinutes: preferences.sleepMinutes) else { return false }
   return Date().timeIntervalSince(lastUsed) >= delay
  }
  var results: [[String: String]] = []
  let miniPages = engine.features.allFrameMemoryInspection ? miniApps.websiteApps.compactMap { app in
   miniAppPages[app.id].map { (tab: $0, miniAppID: Optional(app.id)) }
  } : []
  // A bounded pressure pass may spend its entire budget on protected pages.
  // Visit documents that have gone longest without a check before retrying them.
  let candidates = tabs.map { (tab: $0, miniAppID: Optional<String>.none) } + miniPages
  let pages = pressure == nil ? candidates : candidates.sorted {
   ($0.tab.lastPressureInspection, $0.tab.lastUsed) < ($1.tab.lastPressureInspection, $1.tab.lastUsed)
  }
  let deadline = pressure.map { _ in ContinuousClock.now + .seconds(8) }
  var inspections = 0
  for (tab, miniAppID) in pages where tab.live && (target == nil || tab.id == target) {
   if let pressure, let deadline,
    memoryPressureLevel == nil || inspections >= pressure.inspectionLimit || ContinuousClock.now >= deadline { break }
   func protect(_ reason: @autoclosure () -> String) {
    var result = ["id": tab.id, "action": "protected"]
    if diagnostics { result["reason"] = reason() }
    results.append(result)
   }
   let candidate = memoryCandidate(tab, miniAppID: miniAppID)
   let revision = tab.documentRevision
   guard closeCoordinator.intents[tab.instance] == nil, canTrim(tab, lastUsed: candidate.lastUsed),
    TabMemoryPolicy.decision(candidate, activity: .init(), historyCount: 1) != .protect else {
    protect(!canTrim(tab, lastUsed: candidate.lastUsed) ? "pending-operation" : "tab-ineligible"); continue
   }
   if tab.frozen {
    results.append(["id": tab.id, "action": "frozen"]); continue
   }
   if tab.retainedDiscarded {
    results.append(["id": tab.id, "action": "discarded"]); continue
   }
   if tab.idleMemoryRecheck?.delays(trigger, candidate: candidate, revision: revision) == true {
    protect("idle-recheck-deferred"); continue
   }
   func stillEligible() -> Bool {
    profile == owner && !isTransitioning && tab.live && pageForControl(tab.id) === tab
     && tab.documentRevision == revision && candidate.stillMatches(memoryCandidate(tab, miniAppID: miniAppID))
     && closeCoordinator.intents[tab.instance] == nil && canTrim(tab, lastUsed: candidate.lastUsed)
   }
   defer {
    // Reinspecting the same retained page can force renderer heap and DOM
    // queries. Leave pressure relief and explicit requests on their own cadence.
    if trigger == .idle, !tab.frozen, !tab.retainedDiscarded, stillEligible() {
     tab.idleMemoryRecheck = .init(candidate: candidate, revision: revision, checkedAt: .now)
    }
   }
   do {
    inspections += 1
    if pressure != nil { tab.lastPressureInspection = .now }
    let (activity, position) = try await memoryActivity(tab)
    guard stillEligible() else {
     results.append(["id": tab.id, "action": "changed"]); continue
    }
    guard let position, !activity.protected else {
     protect("page-activity"); continue
    }
    // A same-document navigation can add a history entry without changing
    // the URL. Read the native controller on this turn immediately before
    // requesting suspension, after the asynchronous activity probes.
    let historyCount = Int(TAEngineNavigationCount(tab.id, candidate.url))
    switch TabMemoryPolicy.decision(candidate, activity: activity, historyCount: historyCount) {
    case .protect: protect("memory-policy")
    case .freeze:
     if !candidate.selected && engine.features.retainedTabDiscard && !activity.dormantMedia && !activity.retainDocument &&
         (historyCount > 1 || (historyCount == 1 && engine.features.singleEntryRetainedDiscard && (activity.historyState || activity.frameProof != nil))) {
      // The renderer can disappear before the next debounced session save.
      if miniAppID == nil { try saveSessionCheckpoint(restoring: (tab.id, position)) }
      guard TAEngineDiscardInactive(tab.id, tab.generation, candidate.url, Int32(historyCount), activity.frameProof, nextDevToolsRequest()) else {
       if miniAppID == nil { scheduleSave() }
       protect("native-discard-declined"); continue
      }
      tab.restorePosition = position
      tab.retainedDiscarded = true
      results.append(["id": tab.id, "action": "discarded"]); continue
     }
     if engine.features.allFrameMemoryInspection {
      guard TAEngineFreezeInactive(tab.id, tab.generation, candidate.url, Int32(historyCount), activity.frameProof, nextDevToolsRequest()) else {
       protect("native-freeze-declined"); continue
      }
     } else { _ = try await devtools(tab.id, "Page.setWebLifecycleState", ["state": "frozen"]) }
     // Activation can happen while the protocol command is in flight.
     if stillEligible() { tab.frozen = true; results.append(["id": tab.id, "action": "frozen"]) }
     else {
      if profile == owner, tab.live, tab.instance == candidate.instance, closeCoordinator.intents[tab.instance] == nil {
       _ = try? await devtools(tab.id, "Page.setWebLifecycleState", ["state": "active"])
      }
      results.append(["id": tab.id, "action": "changed"])
     }
    case .unload:
     try saveSessionCheckpoint(restoring: (tab.id, position))
     guard closeCoordinator.request(tab.instance, purpose: .suspension) else {
      scheduleSave()
      protect("close-pending"); continue
     }
     tab.restorePosition = position
     TAEngineSuspend(tab.id); results.append(["id": tab.id, "action": "suspension_requested"])
    }
   } catch { protect(error.localizedDescription) }
  }
  return results
 }
 func resumeMemoryPage(_ tab: BrowserTab, evenIfActive: Bool = false) {
  guard tab.frozen || evenIfActive else { return }
  tab.frozen = false
  guard tab.live else { return }
  let instance = tab.instance
  Task { [weak tab] in
   guard let tab, tab.live, tab.instance == instance else { return }
   _ = try? await devtools(tab.id, "Page.setWebLifecycleState", ["state": "active"])
  }
 }
 private func memoryActivity(_ tab: BrowserTab) async throws -> (PageActivity, ScrollPosition?) {
  if engine.features.allFrameMemoryInspection { return try await frameMemoryActivity(tab) }
  let frame = try await devtools(tab.id, "Page.getFrameTree")
  guard let tree = frame["frameTree"] as? [String: Any],
        let mainFrame = tree["frame"] as? [String: Any], let mainFrameID = mainFrame["id"] as? String else {
   throw BrowserFailure(message: "Проверка активности недоступна")
  }
  if let children = tree["childFrames"] as? [Any], !children.isEmpty { return (.init(embedded: true), nil) }
  guard let probe = Bundle.main.url(forResource: "memory-activity", withExtension: "js"),
   let source = try? String(contentsOf: probe, encoding: .utf8) else { throw BrowserFailure(message: "Проверка активности недоступна") }
  let script = "(\(source))()"
  func inspectDocument() async throws -> (PageActivity, ScrollPosition) {
   guard let value = try await evaluate(script, tab: tab.id) as? [String: Any], value["ready"] as? String == "complete",
    let url = value["url"] as? String, url == tab.url, let x = value["x"] as? Double, let y = value["y"] as? Double,
    x.isFinite, y.isFinite else { throw BrowserFailure(message: "Страница ещё меняется") }
   return (.init(media: value["media"] as? Bool != false, forms: value["forms"] as? Bool != false,
                 embedded: value["embedded"] as? Bool != false, beforeUnload: value["beforeUnload"] as? Bool != false,
                 dormantMedia: value["dormantMedia"] as? Bool == true),
           .init(url: url, x: x, y: y))
  }
  let (initial, position) = try await inspectDocument()
  var activity = initial
  if activity.protected { return (activity, nil) }
  // A cross-process frame inside closed shadow DOM is absent from both
  // Page.getFrameTree and window.length. The browser still reports its owner.
  let targets = try await devtools(tab.id, "Target.getTargets", [
   "filter": [["type": "iframe", "exclude": false], ["exclude": true]],
  ])
  guard let frames = targets["targetInfos"] as? [[String: Any]] else {
   throw BrowserFailure(message: "Проверка вложенных страниц недоступна")
  }
  if frames.contains(where: { $0["parentFrameId"] as? String == mainFrameID }) {
   return (.init(embedded: true), nil)
  }
  let object = try await devtools(tab.id, "Runtime.evaluate", ["expression": "window", "objectGroup": "taiga-memory"])
  guard let objectID = (object["result"] as? [String: Any])?["objectId"] as? String else { throw BrowserFailure(message: "Проверка активности недоступна") }
  let listeners: [String: Any]
  do { listeners = try await devtools(tab.id, "DOMDebugger.getEventListeners", ["objectId": objectID]) }
  catch { _ = try? await devtools(tab.id, "Runtime.releaseObjectGroup", ["objectGroup": "taiga-memory"]); throw error }
  _ = try? await devtools(tab.id, "Runtime.releaseObjectGroup", ["objectGroup": "taiga-memory"])
  activity.beforeUnload = (listeners["listeners"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "beforeunload" }
  activity.retainDocument = engine.features.lifecycleHandlerFreeze &&
    (listeners["listeners"] as? [[String: Any]] ?? []).contains { ["pagehide", "unload"].contains($0["type"] as? String ?? "") }
  if activity.beforeUnload { return (activity, nil) }
  _ = try await devtools(tab.id, "WebAudio.disable"); tab.audioContexts.removeAll()
  _ = try await devtools(tab.id, "WebAudio.enable")
  activity.webAudio = !tab.audioContexts.isEmpty
  if !activity.protected {
   (activity.webRTC, activity.historyState, activity.embedded) = try await memoryRendererState(tab)
  }
  if activity.dormantMedia && !activity.protected {
   // Media may have started during the asynchronous activity checks.
   let (latest, _) = try await inspectDocument()
   if latest.protected || !latest.dormantMedia || !tab.audioContexts.isEmpty { return (.init(media: true), nil) }
  }
  return (activity, position)
 }
 private func memoryRendererState(_ tab: BrowserTab) async throws -> (webRTC: Bool, historyState: Bool, embedded: Bool) {
  let group = "taiga-memory-rtc"
  do {
   let prototype = try await devtools(tab.id, "Runtime.evaluate", ["objectGroup": group, "expression": """
    (() => {
     const constructor = globalThis.RTCPeerConnection;
     if (typeof constructor !== 'function' || !Function.prototype.toString.call(constructor).includes('[native code]'))
      throw new Error('WebRTC activity unavailable');
     return constructor.prototype;
    })()
    """])
   guard let prototypeID = (prototype["result"] as? [String: Any])?["objectId"] as? String else {
    throw BrowserFailure(message: "Проверка WebRTC недоступна")
   }
   let peers = try await devtools(tab.id, "Runtime.queryObjects", ["prototypeObjectId": prototypeID, "objectGroup": group])
   guard let peersID = (peers["objects"] as? [String: Any])?["objectId"] as? String else {
    throw BrowserFailure(message: "Проверка WebRTC недоступна")
   }
   let state = try await devtools(tab.id, "Runtime.callFunctionOn", ["objectId": peersID, "arguments": [["objectId": prototypeID]],
    "returnByValue": true, "functionDeclaration": """
    function(prototype) {
     const getter = Object.getOwnPropertyDescriptor(prototype, 'connectionState')?.get;
     if (typeof getter !== 'function' || !Function.prototype.toString.call(getter).includes('[native code]'))
      throw new Error('WebRTC activity unavailable');
     const historyState = Object.getOwnPropertyDescriptor(History.prototype, 'state')?.get;
     const frameCount = Object.getOwnPropertyDescriptor(window, 'length')?.get;
     if (![historyState, frameCount].every(get => typeof get === 'function' && Function.prototype.toString.call(get).includes('[native code]')))
      throw new Error('Navigation activity unavailable');
     return {
      webRTC: this.length > 1000 || this.some(peer => getter.call(peer) !== 'closed'),
      historyState: historyState.call(history) !== null,
      embedded: frameCount.call(window) !== 0
     };
    }
    """])
   guard let value = (state["result"] as? [String: Any])?["value"] as? [String: Bool],
         let open = value["webRTC"], let history = value["historyState"], let embedded = value["embedded"] else {
    throw BrowserFailure(message: "Проверка активности недоступна")
   }
   _ = try await devtools(tab.id, "Runtime.releaseObjectGroup", ["objectGroup": group])
   return (open, history, embedded)
  } catch {
   _ = try? await devtools(tab.id, "Runtime.releaseObjectGroup", ["objectGroup": group])
   throw error
  }
 }
 func restoreScroll(_ tab: BrowserTab) {
  guard let position = tab.restorePosition, position.url == tab.url else { return }
  let instance = tab.instance, revision = tab.documentRevision
  Task {
   guard tab.instance == instance, tab.documentRevision == revision, tab.restorePosition == position,
         let encoded = try? JSONEncoder().encode(position) else { return }
   let script = """
   ((position) => new Promise(resolve => {
     const initial = [scrollX, scrollY];
     const deadline = performance.now() + 8000;
     const listeners = new AbortController();
     const timer = setInterval(restore, 150);
     function finish(consumed) {
       clearInterval(timer);
       listeners.abort();
       resolve(consumed);
     }
     function restore() {
       if (location.href !== position.url) { finish(false); return; }
       if (scrollX !== initial[0] || scrollY !== initial[1]) { finish(true); return; }
       const root = document.scrollingElement;
       const reachable = root &&
         Math.abs(position.x) <= root.scrollWidth - root.clientWidth + 1 &&
         Math.abs(position.y) <= root.scrollHeight - root.clientHeight + 1;
       if (!reachable && performance.now() < deadline) return;
       scrollTo({left: position.x, top: position.y, behavior: "instant"});
       finish(true);
     }
     for (const type of ["wheel", "touchstart", "pointerdown", "keydown"]) {
       addEventListener(type, event => { if (event.isTrusted) finish(true); },
         {capture: true, passive: true, signal: listeners.signal});
     }
     addEventListener("pagehide", () => finish(false), {once: true, signal: listeners.signal});
     restore();
   }))(\(String(decoding: encoded, as: UTF8.self)))
   """
   if (try? await evaluate(script, tab: tab.id) as? Bool) == true,
      tab.instance == instance, tab.documentRevision == revision, tab.restorePosition == position {
    tab.restorePosition = nil; scheduleSave()
   }
  }
 }
}
