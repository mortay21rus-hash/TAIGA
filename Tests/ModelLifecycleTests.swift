import AppKit
import JavaScriptCore
@main struct ModelLifecycleTests {
 @MainActor static func main() async throws {
  _ = NSApplication.shared.setActivationPolicy(.prohibited)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-model-tests-" + UUID().uuidString)
  let suite = "app.taiga.tests." + UUID().uuidString
  setenv("TAIGA_DATA_DIR", root.path, 1); setenv("TAIGA_DEFAULTS_SUITE", suite, 1)
  defer { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
  func check(_ condition: @autoclosure () -> Bool, _ name: String) { guard condition() else { fatalError(name) }; print("PASS \(name)") }
  func drainActivation() async { await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } } }
  for target in ["quit", "profile"] {
   setenv("TAIGA_DATA_DIR", root.appendingPathComponent("late-selection-" + target).path, 1)
   let leaving = BrowserModel()
   let closed = BrowserTab(.init(id: "already-closed", url: "https://closed.example.test/", title: "Closed", pinned: false))
   let waiting = BrowserTab(.init(id: "still-closing", url: "https://waiting.example.test/", title: "Waiting", pinned: false))
   closed.live = true; waiting.live = true; leaving.tabs = [closed, waiting]; leaving.selected = closed.id
   if target == "quit" { leaving.quit() } else { leaving.switchProfile("work") }
   leaving.receive(["event": "closed", "tab": closed.id, "generation": closed.generation])
   check(leaving.isTransitioning && !closed.live && waiting.live, "\(target) keeps a closed restorable tab while the next browser is pending")
   TestEngine.reset(); leaving.select(closed.id)
   check(TestEngine.creates.isEmpty && !closed.live, "late selection cannot recreate a browser during \(target)")
   leaving.receive(["event": "close_cancelled", "tab": waiting.id, "generation": waiting.generation])
   TestEngine.reset(); leaving.select(closed.id)
   check(!leaving.isTransitioning && closed.live && TestEngine.creates.count == 1,
         "a closed tab can load again after cancelled \(target)")
   closed.live = false; waiting.live = false
   leaving.saveTask?.cancel()
  }
  setenv("TAIGA_DATA_DIR", root.appendingPathComponent("late-final-selection").path, 1)
  let finalSelection = BrowserModel()
  let finalPage = BrowserTab(.init(id: "final-closed", url: "https://final.example.test/", title: "Final", pinned: false))
  finalPage.live = true; finalSelection.tabs = [finalPage]; finalSelection.selected = finalPage.id
  finalSelection.quit(); finalSelection.receive(["event": "closed", "tab": finalPage.id, "generation": finalPage.generation])
  check(finalSelection.finalizingQuit && !finalPage.live, "the final close retains the tab for next startup")
  TestEngine.reset(); finalSelection.select(finalPage.id)
  check(TestEngine.creates.isEmpty && !finalPage.live, "late selection cannot create a browser after final quit begins")
  finalSelection.saveTask?.cancel()
  setenv("TAIGA_DATA_DIR", root.appendingPathComponent("idle").path, 1)
  let idleModel = BrowserModel()
  let reader = BrowserTab(.init(id: "reader", url: "https://idle.example.test/", title: "Reader", pinned: false))
  reader.live = true
  reader.lastUsed = Date(timeIntervalSinceNow: -1800)
  let idleControl = idleModel.current!
  idleModel.tabs.append(reader); idleModel.selected = reader.id
  let leavingAt = Date()
  idleModel.select(idleControl.id)
  check(reader.lastUsed >= leavingAt, "the idle interval for a previously active page starts when the user leaves it")
  reader.lastUsed = Date(timeIntervalSinceNow: -1800)
  let navigationAt = Date()
  idleModel.navigate("https://idle.example.test/next", tab: reader)
  check(reader.lastUsed >= navigationAt && idleModel.selected == idleControl.id,
        "explicit background navigation renews the tab's idle interval without selecting it")
  idleModel.saveTask?.cancel()
  setenv("TAIGA_DATA_DIR", root.appendingPathComponent("arrangement").path, 1)
  let arrangementModel = BrowserModel()
  let arrangementU = BrowserTab(.init(id: "arrange-u", url: "https://same.example.test/", title: "U", pinned: false))
  let arrangementP = BrowserTab(.init(id: "arrange-p", url: "https://p.example.test/", title: "P", pinned: true))
  let arrangementV = BrowserTab(.init(id: "arrange-v", url: "https://same.example.test/", title: "V", pinned: false))
  let arrangementQ = BrowserTab(.init(id: "arrange-q", url: "https://q.example.test/", title: "Q", pinned: true))
  arrangementModel.tabs = [arrangementU, arrangementP, arrangementV, arrangementQ]; arrangementModel.selected = arrangementV.id
  let arrangementInstances = arrangementModel.tabs.map(\.instance)
  TestEngine.reset()
  let pinChanged = try arrangementModel.setTabPinned(arrangementU.id, pinned: true)
  let pinRepeated = try arrangementModel.setTabPinned(arrangementU.id, pinned: true)
  check(pinChanged && !pinRepeated && arrangementU.pinned, "explicit native pin is idempotent")
  check(arrangementModel.selected == arrangementV.id && arrangementModel.tabs.map(\.instance) == arrangementInstances && TestEngine.creates.isEmpty && TestEngine.closes.isEmpty, "pinning preserves selection, generations and unloaded browser state")
  _ = try arrangementModel.setTabPinned(arrangementU.id, pinned: false)
  let unmovedIndex = try arrangementModel.moveTab(arrangementU.id, to: 0)
  check(unmovedIndex == 2 && arrangementModel.tabs.map(\.id) == [arrangementU.id, arrangementP.id, arrangementV.id, arrangementQ.id], "a move clamped to its current display position does not rewrite stored order")
  let movedUnpinned = try arrangementModel.moveTab(arrangementV.id, to: 0)
  check(movedUnpinned == 2 && arrangementModel.ordered.map(\.id) == [arrangementP.id, arrangementQ.id, arrangementV.id, arrangementU.id], "moving an unpinned tab clamps to its own group and preserves unrelated order")
  check(arrangementModel.tabs.filter { $0.id != arrangementV.id }.map(\.id) == [arrangementU.id, arrangementP.id, arrangementQ.id], "moving one tab preserves the stored relative order of every unrelated tab")
  let movedPinned = try arrangementModel.moveTab(arrangementP.id, to: 3)
  check(movedPinned == 1 && arrangementModel.ordered.map(\.id) == [arrangementQ.id, arrangementP.id, arrangementV.id, arrangementU.id], "moving a pinned tab stays inside the pinned group")
  check(arrangementModel.selected == arrangementV.id && arrangementModel.tabs.filter { $0.url == arrangementU.url }.count == 2 && TestEngine.creates.isEmpty && TestEngine.closes.isEmpty, "reordering retains deliberate duplicate URLs without navigation or activation")
  let arrangementBeforeInvalid = arrangementModel.tabs.map(\.saved)
  for index in [-1, 4, Int.max] {
   do { _ = try arrangementModel.moveTab(arrangementU.id, to: index); fatalError("invalid display index accepted") } catch {}
  }
  do { _ = try arrangementModel.setTabPinned("missing", pinned: true); fatalError("missing tab accepted") } catch {}
  check(arrangementModel.tabs.map(\.saved) == arrangementBeforeInvalid, "invalid tab arrangement requests leave all tab data unchanged")
  arrangementModel.deferredCloseOperation = .profile("work")
  do { _ = try arrangementModel.setTabPinned(arrangementU.id, pinned: true); fatalError("pin during transition accepted") } catch {}
  do { _ = try arrangementModel.moveTab(arrangementU.id, to: 2); fatalError("move during transition accepted") } catch {}
  arrangementModel.deferredCloseOperation = nil
  arrangementModel.closing = true
  do { _ = try arrangementModel.setTabPinned(arrangementU.id, pinned: true); fatalError("pin during shutdown accepted") } catch {}
  arrangementModel.closing = false
  arrangementU.live = true; arrangementModel.close(arrangementU.id)
  do { _ = try arrangementModel.moveTab(arrangementU.id, to: 2); fatalError("closing target moved") } catch {}
  do { _ = try arrangementModel.setTabPinned(arrangementU.id, pinned: true); fatalError("closing target pinned") } catch {}
  arrangementModel.receive(["event": "close_cancelled", "tab": arrangementU.id, "generation": arrangementU.generation])
  check(arrangementModel.tabs.map(\.saved) == arrangementBeforeInvalid, "transitions, shutdown and a target awaiting close cannot mutate arrangement")
  arrangementModel.save(); arrangementModel.saveTask?.cancel()
  let arrangementSaved = try SessionImportStore(directory: arrangementModel.directory).loadSession(profile: arrangementModel.profile)
  check(arrangementSaved?.tabs == arrangementModel.persistedSession.tabs && arrangementSaved?.selected == arrangementV.id, "tab order and pin state persist with the original selection")
  arrangementU.frozen = true
  var memoryCommands: [String] = []
  TestEngine.protocolCall = { id, request, method, parameters in
   memoryCommands.append(method + ":" + parameters)
   arrangementModel.receive(["event": "devtools", "tab": id, "generation": arrangementU.generation,
                             "id": request, "success": true, "payload": "{}"])
  }
  let frozenResult = await arrangementModel.trimMemory(tab: arrangementU.id, trigger: .manual)
  check(frozenResult.first?["action"] == "frozen" && memoryCommands.isEmpty,
        "trimming an already-frozen tab skips renderer inspection")
  _ = try arrangementModel.setTabPinned(arrangementU.id, pinned: true)
  await drainActivation()
  check(!arrangementU.frozen && memoryCommands == [#"Page.setWebLifecycleState:{"state":"active"}"#],
        "pinning a frozen tab resumes its native page")
  _ = try arrangementModel.setTabPinned(arrangementU.id, pinned: false)
  func reloadEvent(_ phase: String) {
   arrangementModel.receive(["event": "navigation", "tab": arrangementU.id,
    "generation": arrangementU.generation, "phase": phase, "url": arrangementU.url])
  }
  for invalidation in ["reload", "commit", "idle-disabled"] {
   TestEngine.reset()
   TestEngine.navigationCount = 1
   arrangementModel.preferences.sleepMinutes = 15
   arrangementU.lastUsed = Date(timeIntervalSinceNow: -3600)
   if invalidation == "commit" { reloadEvent("request") }
   var changedDuringProbe = false
   TestEngine.protocolCall = { id, request, method, parameters in
    let payload: [String: Any]
    switch method {
    case "Page.getFrameTree":
     payload = ["frameTree": ["frame": ["id": "main-frame"]]]
    case "Runtime.evaluate" where parameters.contains(#""expression":"window""#):
     payload = ["result": ["objectId": "window"]]
    case "Runtime.evaluate" where parameters.contains("RTCPeerConnection"):
     payload = ["result": ["objectId": "prototype"]]
    case "Runtime.evaluate":
     payload = ["result": ["value": ["ready": "complete", "url": arrangementU.url, "x": 0, "y": 0,
      "media": false, "forms": false, "embedded": false, "beforeUnload": false]]]
    case "Target.getTargets":
     payload = ["targetInfos": []]
    case "DOMDebugger.getEventListeners":
     payload = ["listeners": []]
    case "Runtime.queryObjects":
     payload = ["objects": ["objectId": "peers"]]
    case "Runtime.callFunctionOn":
     payload = ["result": ["value": ["webRTC": false, "historyState": false, "embedded": false]]]
    case "Runtime.releaseObjectGroup" where parameters.contains("taiga-memory-rtc"):
     if invalidation == "idle-disabled" { arrangementModel.preferences.sleepMinutes = 0 }
     else {
      if invalidation == "reload" { reloadEvent("request") }
      reloadEvent("committed")
     }
     changedDuringProbe = true
     payload = [:]
    default:
     payload = [:]
    }
    arrangementModel.receive(["event": "devtools", "tab": id, "generation": arrangementU.generation,
     "id": request, "success": true, "payload": String(decoding: try! JSONSerialization.data(withJSONObject: payload), as: UTF8.self)])
   }
   let trimmed = await arrangementModel.trimMemory(tab: arrangementU.id, trigger: invalidation == "idle-disabled" ? .idle : .manual)
   check(changedDuringProbe, "the test changes the tab or its settings after sampling renderer activity")
   check(trimmed.first?["action"] == "changed" && TestEngine.closes.isEmpty && arrangementU.live,
    "an in-flight memory check is cancelled after \(invalidation)")
  }
  arrangementModel.saveTask?.cancel(); TestEngine.protocolCall = nil
  setenv("TAIGA_DATA_DIR", root.path, 1); TestEngine.reset()
  let networkFeatures = try JSONDecoder().decode(EngineFeatures.self, from: Data(#"{"nativeExtensionNetwork":true}"#.utf8))
  let networkJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(networkFeatures)) as! [String: Any]
  check(networkJSON["nativeExtensionNetwork"] as? Bool == true, "network capability survives decoding and encoding")
  let legacyFeatures = try JSONDecoder().decode(EngineFeatures.self, from: Data("{}".utf8))
  let legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyFeatures)) as! [String: Any]
  check(legacyJSON["nativeExtensionNetwork"] as? Bool == false, "legacy SDK disables native extension network")
  let activationEngine = try JSONDecoder().decode(EngineCapabilities.self, from: Data(#"{"features":{"nativeTabActivation":true},"verified":false,"proprietaryCodecs":false,"chromiumVersion":"156.0.8078.80"}"#.utf8))
  setenv("TAIGA_DATA_DIR", root.appendingPathComponent("activation").path, 1)
  let activationModel = BrowserModel(engine: activationEngine)
  let activationA = activationModel.newTab("https://example.test/activation-a")
  let activationB = activationModel.newTab("https://example.test/activation-b")
  let activationC = activationModel.newTab("https://example.test/activation-c")
  // The bundled script now computes the overlay state in an isolated frame.
  // Supply the player and its DOM fields, and run the actual status parser.
  var overlay = ["message": "Живые голоса", "status": "success", "loading": "false"]
  guard let script = videoTranslationControlsScript, let context = JSContext(),
        let describe = context.evaluateScript("""
          data => (\(script))().describe({
            root: {querySelector: () => null},
            control: {textContent: data.message, dataset: data}
          })
          """) else { fatalError("Missing video overlay script") }
  TestEngine.protocolCall = { id, number, method, _ in
   let result: [String: Any]
   switch method {
   case "Page.getFrameTree": result = ["frameTree": ["frame": ["id": "main"]]]
   case "Page.createIsolatedWorld": result = ["executionContextId": 1]
   case "Runtime.evaluate":
    guard var state = describe.call(withArguments: [overlay])?.toDictionary() as? [String: Any] else { fatalError("Invalid overlay state") }
    state["priority"] = 2
    result = ["result": ["type": "object", "value": state]]
   default: result = [:]
   }
   let generation = activationModel.tabs.first(where: { $0.id == id })?.generation ?? ""
   activationModel.receive(["event": "devtools", "tab": id, "generation": generation, "id": number, "success": true,
    "payload": String(decoding: try! JSONSerialization.data(withJSONObject: result), as: UTF8.self)])
  }
  let liveStatus = try await activationModel.videoTranslation()
  check(liveStatus["liveVoice"] as? Bool == true && liveStatus["message"] as? String == "Живые голоса", "MCP recognizes the confirmed live-voice success state without a nonexistent menu attribute")
  overlay["message"] = "  Живые\u{00a0}голоса\n"
  let spacedStatus = try await activationModel.videoTranslation()
  check(spacedStatus["liveVoice"] as? Bool == true, "MCP tolerates overlay layout whitespace in the live-voice label")
  for (state, message) in [("ready", "Живые голоса"), ("error", "Живые голоса"), ("success", "Перевод"), ("loading", "Подождите") ] {
   overlay["status"] = state; overlay["message"] = message
   let unknownStatus = try await activationModel.videoTranslation()
   check(unknownStatus["liveVoice"] is NSNull && unknownStatus["status"] as? String == state, "MCP reports unknown voice mode for \(state)/\(message) instead of a false ordinary-voice claim")
  }
  overlay = ["message": "Перевод займёт около минуты", "status": "error", "loading": "true"]
  let processing = try await activationModel.videoTranslation()
  check(processing["phase"] as? String == "processing" && processing["status"] as? String == "error" &&
        processing["loading"] as? String == "true" && processing["liveVoice"] is NSNull,
        "MCP treats the observed Rutube countdown as processing and preserves the raw overlay fields")
  overlay["loading"] = "false"
  let failed = try await activationModel.videoTranslation()
  check(failed["phase"] as? String == "failed", "MCP reports a settled overlay error as a failure")
  overlay = ["message": "Живые голоса", "status": "success", "loading": "true"]
  let replacing = try await activationModel.videoTranslation()
  check(replacing["phase"] as? String == "processing" && replacing["liveVoice"] is NSNull,
        "MCP does not confirm a previous success label while the overlay is processing")
  let replyWithOverlay = TestEngine.protocolCall
  for phase in ["committed", "document"] {
   TestEngine.protocolCall = { id, number, method, params in
    let generation = activationModel.tabs.first(where: { $0.id == id })?.generation ?? ""
    activationModel.receive(["event": "navigation", "tab": id, "generation": generation, "phase": phase])
    replyWithOverlay?(id, number, method, params)
   }
   if phase == "committed" {
    let result = try await activationModel.videoTranslation()
    check(result["phase"] as? String == "processing", "finishing the same document does not cancel video translation")
   } else {
    var cancelled = false
    do { _ = try await activationModel.videoTranslation() }
    catch { cancelled = error.localizedDescription == "Вкладка изменилась во время перевода видео" }
    check(cancelled, "committing a new document cancels an in-flight video command")
   }
  }
  TestEngine.protocolCall = nil
  func requestActivation(_ tab: BrowserTab) { activationModel.receive(["event": "activation", "tab": tab.id, "generation": tab.generation]) }
  activationModel.select(activationA.id)
  activationModel.receive(["event": "focus", "tab": activationB.id, "generation": activationB.generation])
  check(activationModel.selected == activationA.id, "new activation protocol ignores incidental focus of an ordinary embedded tab")
  requestActivation(activationB)
  check(activationModel.selected == activationA.id, "explicit activation defers native mutation until the Chromium API stack unwinds")
  await drainActivation()
  check(activationModel.selected == activationB.id, "explicit activation selects an already-live embedded tab")
  requestActivation(activationA); requestActivation(activationC)
  await drainActivation()
  check(activationModel.selected == activationC.id, "latest explicit activation wins before deferred delivery")
  requestActivation(activationB); requestActivation(activationC)
  await drainActivation()
  check(activationModel.selected == activationC.id, "a request for the already-selected tab supersedes an older queued target")
  requestActivation(activationB); activationModel.select(activationA.id)
  await drainActivation()
  check(activationModel.selected == activationA.id, "a newer native selection supersedes deferred extension activation")
  requestActivation(activationB); activationModel.navigate("https://example.test/new-navigation")
  await drainActivation()
  check(activationModel.selected == activationA.id, "navigation in the selected tab supersedes deferred activation")
  requestActivation(activationB)
  activationModel.receive(["event": "navigation", "tab": activationA.id, "generation": activationA.generation, "phase": "request", "url": "https://example.test/link"])
  await drainActivation()
  check(activationModel.selected == activationA.id, "website navigation in the selected tab supersedes deferred activation")
  requestActivation(activationB); activationModel.close(activationB.id)
  await drainActivation()
  check(activationModel.selected == activationA.id, "a target awaiting close cannot be activated")
  activationModel.receive(["event": "close_cancelled", "tab": activationB.id, "generation": activationB.generation])
  requestActivation(activationB); activationB.generation = UUID().uuidString
  await drainActivation()
  check(activationModel.selected == activationA.id, "a replaced generation rejects deferred activation")
  activationModel.receive(["event": "activation", "tab": activationB.id, "generation": "obsolete"])
  await drainActivation()
  check(activationModel.selected == activationA.id, "an obsolete activation message is ignored")
  requestActivation(activationB); activationModel.profile = "agent"
  await drainActivation()
  check(activationModel.selected == activationA.id, "a profile switch rejects activation belonging to the previous profile")
  activationModel.profile = "personal"
  activationModel.tabs = [activationA, activationB, activationC]; activationC.pinned = true
  activationModel.select(activationC.id)
  _ = activationModel.handleShortcut(key: 9, modifiers: .control)
  check(activationModel.selected == activationA.id, "keyboard cycling follows the displayed pinned-first tab order")
  activationModel.select(activationC.id)
  _ = activationModel.handleShortcut(key: 219, modifiers: [.command, .shift])
  check(activationModel.selected == activationB.id, "previous-tab keyboard cycling wraps to the last displayed tab")
  activationModel.close(activationA.id); activationModel.select(activationC.id)
  _ = activationModel.handleShortcut(key: 9, modifiers: .control)
  check(activationModel.selected == activationB.id, "keyboard cycling skips a tab awaiting a close decision")
  activationModel.receive(["event": "close_cancelled", "tab": activationA.id, "generation": activationA.generation])
  activationModel.receive(["event": "adopted", "tab": "new-protocol-standalone", "generation": "standalone-generation", "url": "about:blank", "profile": "personal", "standalone": true, "activate": false])
  activationModel.receive(["event": "focus", "tab": "new-protocol-standalone", "generation": "standalone-generation"])
  check(activationModel.selected == "new-protocol-standalone", "new activation protocol preserves explicit native standalone-window focus")
  activationModel.saveTask?.cancel()
  setenv("TAIGA_DATA_DIR", root.path, 1); TestEngine.reset()
  let restoredHome = BrowserTab(.init(id: "imported-home", url: "chrome://newtab/", title: "Old browser home", pinned: false))
  check(restoredHome.isNewTab && restoredHome.url == "taiga://newtab" && restoredHome.title == "Новая вкладка", "restoring an imported browser home uses native TAIGA state and title")
  let model = BrowserModel()
  let importedHome = model.newTab("chrome://newtab/")
  check(importedHome.isNewTab && !importedHome.live && !TestEngine.creates.contains(where: { $0.id == importedHome.id }), "opening an imported home bookmark creates no Chromium web surface")
  let first = model.newTab("https://example.test/form")
  TestEngine.reset()
  model.close(first.id)
  check(model.tabs.contains(where: { $0.id == first.id }), "live tab remains in session while close awaits Chromium")
  check(TestEngine.closes == [first.id], "close reaches the engine exactly once")
  model.close(first.id)
  check(TestEngine.closes.count == 1, "duplicate close cannot create duplicate dialogs")
  model.save()
  let pending: SavedSession? = model.read("session-\(model.profile).json")
  check(pending?.tabs.contains(where: { $0.id == first.id }) == true, "durable session keeps a tab with an unresolved dialog")
  model.receive(["event": "close_cancelled", "tab": first.id, "generation": first.generation, "url": first.url])
  check(model.tabs.contains(where: { $0.id == first.id }) && model.closeCoordinator.intents.isEmpty, "cancelled close leaves tab available")
  model.close(first.id)
  model.receive(["event": "closed", "tab": first.id, "generation": first.generation])
  check(!model.tabs.contains(where: { $0.id == first.id }), "committed close removes the tab")
  check(model.recentlyClosed.last?.id == first.id, "only a confirmed close enters recently closed tabs")
  TestEngine.reset(); model.reopenClosedTab()
  let reopened = model.current!
  check(reopened.url == first.url && reopened.id != first.id && TestEngine.creates.count == 1, "reopening retains the URL with a new generation and a fresh tab identity")
  model.receive(["event": "closed", "tab": first.id, "generation": first.generation])
  check(reopened.live && model.tabs.contains(where: { $0.id == reopened.id }), "old close callbacks cannot destroy a reopened tab")
  let second = model.newTab("https://example.test/second")
  let focusNeighbor = model.newTab("https://example.test/focus-neighbor")
  model.select(second.id)
  model.receive(["event": "activation", "tab": focusNeighbor.id, "generation": focusNeighbor.generation])
  await drainActivation()
  check(model.selected == second.id, "legacy engines do not accept activation messages without the protocol capability")
  model.receive(["event": "focus", "tab": focusNeighbor.id, "generation": focusNeighbor.generation])
  check(model.selected == focusNeighbor.id, "normal Chromium activation of an existing ordinary tab remains supported")
  model.select(second.id)
  model.close(reopened.id)
  model.receive(["event": "focus", "tab": focusNeighbor.id, "generation": focusNeighbor.generation])
  check(model.selected == second.id && model.address == second.url, "focus restoration during another tab close cannot override a newer explicit selection")
  model.receive(["event": "focus", "tab": reopened.id, "generation": reopened.generation])
  check(model.selected == second.id, "focus arriving while a background page closes cannot steal selection")
  model.receive(["event": "close_cancelled", "tab": reopened.id, "generation": reopened.generation, "url": reopened.url])
  model.select(second.id)
  model.receive(["event": "focus", "tab": focusNeighbor.id, "generation": focusNeighbor.generation])
  check(model.selected == focusNeighbor.id, "ordinary Chromium activation resumes after a cancelled close")
  model.close(focusNeighbor.id)
  model.receive(["event": "closed", "tab": focusNeighbor.id, "generation": focusNeighbor.generation])
  model.select(second.id)
  model.receive(["event": "adopted", "tab": "native-focus-window", "generation": "native-focus-generation", "url": "chrome://extensions/", "profile": "personal", "standalone": true, "activate": false])
  model.receive(["event": "focus", "tab": "native-focus-window", "generation": "native-focus-generation"])
  check(model.selected == "native-focus-window", "a separately focusable native browser window still activates its tab")
  model.close("native-focus-window"); model.select(second.id)
  model.receive(["event": "focus", "tab": "native-focus-window", "generation": "native-focus-generation"])
  check(model.selected == second.id, "a closing standalone window cannot override a newer selection")
  model.receive(["event": "closed", "tab": "native-focus-window", "generation": "native-focus-generation"])
  TestEngine.reset(); model.quit()
  check(model.isTransitioning && !TestEngine.quitting, "quit waits for browser confirmation before terminating")
  model.receive(["event": "close_cancelled", "tab": second.id, "generation": second.generation, "url": second.url])
  check(!model.isTransitioning && !model.closing && !TestEngine.quitting, "cancelled quit leaves persistence and controls active")
  let third = model.newTab("https://example.test/third")
  check(model.tabs.contains(where: { $0.id == third.id }), "new tabs work after cancelling quit")
  TestEngine.reset(); model.switchProfile("work")
  check(model.profile != "work" && TestEngine.closes.count == 1, "profile switch waits and closes one browser at a time")
  let current = model.tabs.first(where: { $0.id == TestEngine.closes[0] })!
  model.receive(["event": "close_cancelled", "tab": current.id, "generation": current.generation, "url": current.url])
  check(model.profile != "work" && !model.isTransitioning, "cancelled profile switch retains the current profile")
  let oldGeneration = third.generation
  third.generation = "replacement-generation"
  model.receive(["event": "closed", "tab": third.id, "generation": oldGeneration])
  check(model.tabs.contains(where: { $0.id == third.id }) && third.live, "late callback cannot remove a replacement instance")
  model.eventSubscriptions.insert(third.instance)
  for n in 0..<205 { model.receive(["event": "devtools_event", "tab": third.id, "generation": third.generation, "method": "Log.entryAdded", "payload": "{\"number\":\(n)}"]) }
  check(model.protocolEvents[third.id]?.count == 200, "protocol event buffer is bounded")
  check(model.protocolEvents[third.id]?.first?["params"] as? [String: Int] == ["number": 5], "protocol buffer retains the newest events")
  model.receive(["event": "devtools_event", "tab": third.id, "generation": oldGeneration, "method": "Log.entryAdded", "payload": "{}"])
  check(model.protocolEvents[third.id]?.count == 200, "stale protocol events cannot enter a replacement instance")
  model.select(second.id); TestEngine.reset()
  model.receive(["event": "adopted", "tab": "synthetic-popup", "generation": "popup-generation", "url": "https://example.test/auth", "profile": "personal", "opener": second.id, "transient": true, "activate": true])
  check(model.current?.id == "synthetic-popup" && model.current?.live == true && TestEngine.creates.isEmpty, "a real popup is adopted without recreating its WebContents")
  model.save()
  let popupSession: SavedSession? = model.read("session-personal.json")
  check(popupSession?.tabs.contains(where: { $0.id == "synthetic-popup" }) == false, "transient authentication popups are not restored as login URLs")
  model.close("synthetic-popup")
  model.receive(["event": "closed", "tab": "synthetic-popup", "generation": "popup-generation"])
  check(model.selected == second.id, "closing a popup returns to its opener")
  let downloadTab = model.newTab("https://example.test/archive.zip")
  model.receive(["event": "download_started", "tab": downloadTab.id, "generation": downloadTab.generation, "sourceURL": downloadTab.url, "committedURL": "about:blank"])
  check(downloadTab.saved.url == "taiga://newtab", "download-only navigation is not replayed when restoring a session")
  model.navigate("https://example.test/page", tab: downloadTab)
  check(downloadTab.saved.url == "https://example.test/page", "normal navigation clears the download restoration override")
  model.receive(["event": "download", "id": 12, "profile": "work", "name": "synthetic.txt", "path": "/tmp/synthetic.txt", "percent": 25])
  check(model.downloads.isEmpty, "background profile downloads stay out of the current profile")
  model.receive(["event": "download", "id": 12, "profile": "personal", "name": "synthetic.txt", "path": "/tmp/synthetic.txt", "percent": 30])
  let downloadID = model.downloads.first?.id
  model.receive(["event": "download", "id": 12, "profile": "personal", "name": "synthetic.txt", "path": "/tmp/synthetic.txt", "percent": 45, "paused": true])
  check(model.downloads.count == 1 && model.downloads.first?.id == downloadID && model.downloads.first?.paused == true, "progress preserves download identity and pause state")
  model.receive(["event": "download", "id": 12, "profile": "personal", "name": "synthetic.txt", "path": "/tmp/synthetic.txt", "percent": 100, "complete": true])
  model.receive(["event": "download", "id": 12, "profile": "personal", "name": "synthetic.txt", "path": "/tmp/synthetic.txt", "percent": 100, "complete": true])
  check(model.downloads.count == 1, "duplicate completion cannot create duplicate download history")
  let recorded: [Download]? = model.read("downloads-personal.json")
  check(recorded?.count == 1 && recorded?.first?.complete == true, "completed downloads survive a browser restart")
  model.receive(["event": "download", "id": 13, "profile": "personal", "name": "second.txt", "percent": 10])
  let downloadOrder = model.downloads.map(\.id)
  model.receive(["event": "download", "id": 12, "profile": "personal", "name": "synthetic.txt", "percent": 100, "complete": true])
  check(model.downloads.map(\.id) == downloadOrder, "progress updates do not reorder download rows")
  let retryID = model.downloads.first?.id
  model.receive(["event": "download", "id": 13, "profile": "personal", "name": "second.txt", "path": "/tmp/second.txt.crdownload", "percent": 45, "interrupted": true, "resumable": true])
  let interrupted: [Download]? = model.read("downloads-personal.json")
  check(interrupted?.first?.percent == 45 && interrupted?.first?.id == retryID && interrupted?.first?.cancelled == false, "an interruption is persisted separately from cancellation, with the last progress")
  model.receive(["event": "download", "id": 13, "profile": "personal", "name": "second.txt", "path": "/tmp/second.txt.crdownload", "percent": 65])
  let resumed: [Download]? = model.read("downloads-personal.json")
  check(resumed?.first?.percent == 65 && resumed?.first?.id == retryID && resumed?.first?.cancelled == false, "resumption keeps the row and replaces its interrupted checkpoint")
  let reopenedDownloads = BrowserModel().downloads
  check(reopenedDownloads.first?.percent == 65 && reopenedDownloads.first?.cancelled == false, "a cold restart preserves unfinished progress without recording an explicit cancellation")
  let shutdownRow: [String: Any] = ["event": "download", "id": 14, "profile": "personal", "name": "resumable.zip",
     "nativeStart": "13400000000000", "path": "/tmp/resumable.zip.crdownload", "percent": 21]
  model.receive(shutdownRow)
  let shutdownID = model.downloads.first?.id
  let restarted = BrowserModel()
  check(restarted.downloads.first?.id == shutdownID && restarted.downloads.first?.canResume == false, "cold history cannot resume until the engine reconnects the saved download")
  restarted.receive(shutdownRow.merging(["name": "Файл", "interrupted": true, "resumable": true, "shutdownPaused": true]) { _, new in new })
  check(restarted.downloads.first?.id == shutdownID && restarted.downloads.first?.name == "resumable.zip" && restarted.downloads.first?.canResume == true && restarted.downloads.first?.canCancel == true, "the matched engine record regains controls and keeps its identity and name after restart")
  restarted.receive(shutdownRow.merging(["nativeStart": "13400000000001"]) { _, new in new })
  check(restarted.downloads.first?.id != shutdownID && restarted.downloads.contains(where: { $0.id == shutdownID }), "a reused native number with a different start time cannot replace the old download")
  let survivingDownload = restarted.downloads.first!.id
  do { try restarted.removeDownloadFromList(survivingDownload); preconditionFailure("active download disappeared") }
  catch { print("PASS removing a download entry requires a finished transfer") }
  let finishedFile = root.appendingPathComponent("owned-completed-download.bin")
  let downloadedBytes = Data("owned completed download".utf8)
  try downloadedBytes.write(to: finishedFile)
  let completion = shutdownRow.merging(["complete": true, "percent": 100, "path": finishedFile.path]) { _, new in new }
  restarted.receive(completion)
  try restarted.removeDownloadFromList(shutdownID!)
  let disk: [Download] = restarted.read("downloads-personal.json") ?? []
  let removed = disk.first { $0.id == shutdownID }
  check(removed?.removedFromList == true && removed?.name.isEmpty == true && removed?.path.isEmpty == true,
        "the removed entry keeps only the identity needed to suppress replay")
  let fileAfterRemoval = try Data(contentsOf: finishedFile)
  check(fileAfterRemoval == downloadedBytes, "removing a download entry leaves the downloaded file exact")
  let afterRemoval = BrowserModel()
  afterRemoval.receive(completion)
  check(!afterRemoval.downloads.contains(where: { $0.id == shutdownID }) &&
        afterRemoval.downloads.contains(where: { $0.id == survivingDownload }),
        "a cold start and late native update cannot restore a removed entry or erase a different download")

  setenv("TAIGA_DATA_DIR", root.appendingPathComponent("download-memory").path, 1)
  let downloadMemory = BrowserModel()
  let origin = BrowserTab(.init(id: "download-owner", url: "https://owner.example/", title: "Owner", pinned: false))
  let unrelated = BrowserTab(.init(id: "download-unrelated", url: "https://unrelated.example/", title: "Unrelated", pinned: false))
  origin.live = true; unrelated.live = true
  downloadMemory.tabs.append(contentsOf: [origin, unrelated])
  let provenOrigin: [String: Any] = ["event": "download", "profile": downloadMemory.profile, "id": 71,
     "tab": origin.id, "generation": origin.generation, "knownOrigin": true, "percent": 20]
  downloadMemory.receive(provenOrigin)
  check(downloadMemory.memoryCandidate(origin).downloading && !downloadMemory.memoryCandidate(unrelated).downloading,
        "a known active download protects its origin and leaves unrelated tabs eligible")
  let unknownOrigin: [String: Any] = ["event": "download", "profile": downloadMemory.profile, "id": 72,
     "tab": origin.id, "generation": "stale-generation", "knownOrigin": true, "percent": 25]
  downloadMemory.receive(unknownOrigin)
  check(downloadMemory.memoryCandidate(unrelated).downloading, "an active download with an unproven origin protects all tabs")
  downloadMemory.receive(unknownOrigin.merging(["cancelled": true]) { _, new in new })
  check(!downloadMemory.memoryCandidate(unrelated).downloading && downloadMemory.memoryCandidate(origin).downloading,
        "ending an unknown transfer leaves only the known origin protected")
  origin.generation = UUID().uuidString
  check(!downloadMemory.memoryCandidate(origin).downloading,
        "a detached download does not protect a new generation of the same tab")
  setenv("TAIGA_DATA_DIR", root.path, 1)

  let sleepy = model.newTab("https://example.test/long-article")
  model.select(second.id)
  let sleepingInstance = sleepy.instance
  sleepy.restorePosition = .init(url: sleepy.url, x: 0, y: 1450)
  _ = model.closeCoordinator.request(sleepy.instance, purpose: .suspension)
  model.receive(["event": "closed", "tab": sleepy.id, "generation": sleepy.generation])
  check(model.tabs.contains(where: { $0.id == sleepy.id }) && !sleepy.live, "confirmed suspension retains the tab and releases its live instance")
  check(sleepy.generation != sleepingInstance.generation, "suspension rotates the native generation before lazy wake")
  model.save()
  let sleepingSession: SavedSession? = model.read("session-personal.json")
  check(sleepingSession?.tabs.first(where: { $0.id == sleepy.id })?.scroll?.y == 1450, "suspended scroll position survives session persistence")
  TestEngine.reset(); model.select(sleepy.id)
  check(sleepy.live && TestEngine.creates == [.init(id: sleepy.id, generation: sleepy.generation)], "waking a suspended tab creates exactly one fresh native generation")
  model.receive(["event": "closed", "tab": sleepy.id, "generation": sleepingInstance.generation])
  check(sleepy.live, "late close from a suspended generation cannot remove a woken tab")
  _ = model.closeCoordinator.request(sleepy.instance, purpose: .suspension)
  model.receive(["event": "close_cancelled", "tab": sleepy.id, "generation": sleepy.generation])
  check(sleepy.live && model.closeCoordinator.intents[sleepy.instance] == nil && !model.isTransitioning, "late unload protection cancellation keeps the page live and clears suspension intent")
  let returning = model.newTab("https://example.test/returning")
  model.select(second.id)
  _ = model.closeCoordinator.request(returning.instance, purpose: .suspension)
  model.select(returning.id)
  let returningGeneration = returning.generation
  model.receive(["event": "closed", "tab": returning.id, "generation": returningGeneration])
  try await Task.sleep(for: .milliseconds(30))
  check(model.selected == returning.id && returning.live && returning.generation != returningGeneration, "returning during pending suspension automatically wakes the selected tab")
  // Finish the synthetic wake before testing a subsequent ordinary navigation.
  model.receive(["event": "navigation", "tab": returning.id, "generation": returning.generation, "phase": "request", "url": returning.url])
  returning.translated = true; returning.translationAutoChecked = true; returning.translationSuppressed = true
  returning.translationFrames["main"] = .init(frameID: "main", contextID: 42, sessionID: nil)
  returning.translationFrames["child"] = .init(frameID: "child", contextID: 42, sessionID: "child-session")
  let obsoleteTranslation = TranslationIntent(instance: returning.instance, profile: model.profile, url: returning.url)
  model.translationIntent = obsoleteTranslation; model.translating = true
  model.receive(["event": "navigation", "tab": returning.id, "generation": returning.generation, "phase": "request", "url": returning.url])
  check(!model.translating && model.translationIntent == nil && !returning.translated && returning.translationFrames.isEmpty, "same-URL navigation cancels translation and every frame's isolated context")
  check(!returning.translationAutoChecked && !returning.translationSuppressed, "new document resets the per-page original choice and automatic language check")
  let memoryOriginal = model.newTab("https://translation-memory.example.test/original")
  memoryOriginal.translationSuppressed = true; memoryOriginal.translationAutoChecked = true
  model.select(second.id)
  let memoryOriginalInstance = memoryOriginal.instance
  _ = model.closeCoordinator.request(memoryOriginalInstance, purpose: .suspension)
  model.receive(["event": "closed", "tab": memoryOriginal.id, "generation": memoryOriginalInstance.generation])
  model.select(memoryOriginal.id)
  model.receive(["event": "navigation", "tab": memoryOriginal.id, "generation": memoryOriginal.generation, "phase": "request", "url": memoryOriginal.url])
  check(memoryOriginal.translationSuppressed && memoryOriginal.translationAutoChecked, "memory wake keeps the user's original-language choice")
  model.receive(["event": "navigation", "tab": memoryOriginal.id, "generation": memoryOriginal.generation, "phase": "request", "url": memoryOriginal.url])
  check(!memoryOriginal.translationSuppressed && !memoryOriginal.translationAutoChecked, "ordinary same-URL navigation resets original choice after memory intent is consumed")
  let retainedOriginal = model.newTab("https://translation-memory.example.test/retained")
  retainedOriginal.translationSuppressed = true; retainedOriginal.translationAutoChecked = true
  model.select(second.id); retainedOriginal.retainedDiscarded = true; model.select(retainedOriginal.id)
  model.receive(["event": "navigation", "tab": retainedOriginal.id, "generation": retainedOriginal.generation, "phase": "document", "url": retainedOriginal.url])
  model.receive(["event": "navigation", "tab": retainedOriginal.id, "generation": retainedOriginal.generation, "phase": "request", "url": retainedOriginal.url])
  check(retainedOriginal.translationSuppressed && retainedOriginal.translationAutoChecked, "retained-discard document notification does not erase original-language intent")
  retainedOriginal.translationSuppressed = true; retainedOriginal.translationAutoChecked = true
  model.select(second.id); retainedOriginal.retainedDiscarded = true; model.select(retainedOriginal.id)
  model.receive(["event": "navigation", "tab": retainedOriginal.id, "generation": "obsolete", "phase": "request", "url": retainedOriginal.url])
  model.receive(["event": "navigation", "tab": retainedOriginal.id, "generation": retainedOriginal.generation, "phase": "request", "url": retainedOriginal.url])
  check(retainedOriginal.translationSuppressed, "an obsolete generation cannot consume the pending memory translation choice")
  model.select(second.id); retainedOriginal.retainedDiscarded = true; model.select(retainedOriginal.id)
  model.receive(["event": "navigation", "tab": retainedOriginal.id, "generation": retainedOriginal.generation, "phase": "request", "url": "https://translation-memory.example.test/redirected"])
  check(!retainedOriginal.translationSuppressed && retainedOriginal.translationMemoryURL == nil, "redirecting a memory wake clears the old page's choice")
  retainedOriginal.translationSuppressed = true; retainedOriginal.translationAutoChecked = true
  model.select(second.id); retainedOriginal.retainedDiscarded = true; model.select(retainedOriginal.id)
  model.navigate(retainedOriginal.url, tab: retainedOriginal)
  model.receive(["event": "navigation", "tab": retainedOriginal.id, "generation": retainedOriginal.generation, "phase": "request", "url": retainedOriginal.url])
  check(!retainedOriginal.translationSuppressed && retainedOriginal.translationMemoryURL == nil, "explicit same-URL navigation cancels pending memory translation restoration")
  let manualMemory = model.newTab("https://translation-memory.example.test/manual")
  manualMemory.translated = true; manualMemory.translationManuallyRequested = true
  model.select(second.id)
  let manualMemoryInstance = manualMemory.instance
  _ = model.closeCoordinator.request(manualMemoryInstance, purpose: .suspension)
  model.receive(["event": "closed", "tab": manualMemory.id, "generation": manualMemoryInstance.generation])
  model.select(manualMemory.id)
  model.receive(["event": "navigation", "tab": manualMemory.id, "generation": manualMemory.generation, "phase": "request", "url": manualMemory.url])
  check(manualMemory.translationManuallyRequested && manualMemory.translationNeedsResume && !manualMemory.translationSuppressed, "memory wake resumes a manually translated page independently of automatic translation")
  do {
   let backgroundOriginal = model.newTab("https://translation-memory.example.test/background")
   backgroundOriginal.translationSuppressed = true; backgroundOriginal.translationAutoChecked = true
   model.select(second.id); backgroundOriginal.retainedDiscarded = true
   let previousProtocol = TestEngine.protocolCall
   defer { TestEngine.protocolCall = previousProtocol }
   TestEngine.protocolCall = { id, request, method, _ in
    if method == "TAIGA.wakeDiscarded" {
     model.receive(["event": "navigation", "tab": id, "generation": backgroundOriginal.generation, "phase": "document", "url": backgroundOriginal.url])
     model.receive(["event": "navigation", "tab": id, "generation": backgroundOriginal.generation, "phase": "request", "url": backgroundOriginal.url])
     model.receive(["event": "navigation", "tab": id, "generation": backgroundOriginal.generation, "phase": "committed", "url": backgroundOriginal.url])
     model.receive(["event": "loading", "tab": id, "generation": backgroundOriginal.generation, "loading": false])
    }
    model.receive(["event": "devtools", "tab": id, "generation": backgroundOriginal.generation, "id": request, "success": true, "payload": "{}"])
   }
   try await model.preparePageForControl(backgroundOriginal.id)
   check(backgroundOriginal.translationSuppressed && backgroundOriginal.translationAutoChecked && model.selected == second.id,
         "background MCP wake retains original intent without changing selection")
  }
  func frameEvent(_ method: String, _ params: [String: Any], generation: String? = nil, session: String? = nil) throws {
   var event: [String: Any] = ["event": "devtools_event", "tab": returning.id, "generation": generation ?? returning.generation, "method": method, "payload": String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)]
   if let session { event["sessionId"] = session }
   model.receive(event)
  }
  try frameEvent("Target.attachedToTarget", ["sessionId": "frame-qa", "targetInfo": ["type": "iframe"]])
  check(returning.translationFrameSessions.contains("frame-qa"), "related out-of-process frames are tracked without an agent event subscription")
  try frameEvent("Target.attachedToTarget", ["sessionId": "stale-frame", "targetInfo": ["type": "iframe"]], generation: "obsolete")
  check(!returning.translationFrameSessions.contains("stale-frame"), "late child sessions cannot enter a recreated browser")
  returning.translationFrames["child"] = .init(frameID: "child", contextID: 42, sessionID: "frame-qa")
  try frameEvent("Page.frameNavigated", ["frame": ["id": "child", "url": "https://example.test/new-frame"]], session: "frame-qa")
  check(returning.translationFrames["child"] == nil && returning.translationNeedsScan, "child-frame navigation invalidates its old translation world")
  try frameEvent("Target.detachedFromTarget", ["sessionId": "frame-qa"])
  check(!returning.translationFrameSessions.contains("frame-qa"), "detached iframe sessions are discarded")
  let icon = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  icon.setColor(.systemBlue, atX: 0, y: 0)
  let iconData = icon.representation(using: .png, properties: [:])!
  model.receive(["event": "favicon", "tab": returning.id, "generation": returning.generation, "pageURL": returning.url, "data": iconData.base64EncodedString()])
  check(returning.faviconData == iconData && returning.favicon != nil, "a matching native favicon becomes visible and durable")
  let lazyRestored = BrowserTab(returning.saved)
  check(!lazyRestored.live && lazyRestored.favicon != nil && lazyRestored.faviconData == iconData, "a cold restored tab displays its favicon before starting a renderer")
  model.navigate("https://new-host.example.test/", tab: returning)
  model.receive(["event": "favicon", "tab": returning.id, "generation": returning.generation, "pageURL": "https://example.test/returning", "data": iconData.base64EncodedString()])
  check(returning.faviconData == nil, "a late favicon from the previous host cannot replace the new page's icon")
  var dismissed = false
  model.nativeSheet = (UUID(), { dismissed = true })
  let beforeDialogTabs = model.tabs.map(\.id)
  TestEngine.reset()
  check(model.handleShortcut(key: 84, modifiers: .command) && model.tabs.map(\.id) == beforeDialogTabs, "browser new-tab shortcuts do not escape an active native editor")
  check(model.handleShortcut(key: 87, modifiers: .command) && dismissed && TestEngine.closes.isEmpty, "Cmd-W dismisses a native editor without closing the current website")
  model.nativeSheet = nil
  TestEngine.reset(); model.quit()
  for tab in model.tabs.filter(\.live) { model.receive(["event": "closed", "tab": tab.id, "generation": tab.generation]) }
  check(TestEngine.quitting && model.tabs.contains(where: { $0.id == third.id }), "successful quit preserves restorable tabs")
  model.receive(["event": "close_cancelled", "tab": third.id, "generation": oldGeneration])
  check(model.finalizingQuit, "stale cancellation cannot abort a different shutdown generation")
  model.receive(["event": "close_cancelled", "tab": third.id, "generation": third.generation])
  check(model.finalizingQuit, "cancellation from an already-closed browser cannot abort final shutdown")
  let externalModel = BrowserModel()
  let externalCount = externalModel.tabs.count
  let localFile = URL(fileURLWithPath: "/tmp/Тест браузера.html").absoluteString
  externalModel.receive(["event": "open_urls", "urls": ["https://example.test/from-another-app", localFile, "javascript:alert(1)", "chrome://settings", "https://"]])
  check(externalModel.tabs.count == externalCount + 2 && externalModel.current?.url == localFile, "macOS opens validated web URLs and Unicode files in native tabs without running external script URLs")
  externalModel.nativeSheet = (UUID(), {})
  externalModel.receive(["event": "open_urls", "urls": ["https://example.test/queued"]])
  let queued: [String]? = externalModel.read("pending-open.json")
  check(externalModel.tabs.count == externalCount + 2 && queued == ["https://example.test/queued"], "an external URL waits durably while a native dialog is open")
  externalModel.nativeSheet = nil; externalModel.drainExternalURLs()
  check(externalModel.tabs.count == externalCount + 3 && externalModel.current?.url == "https://example.test/queued", "the deferred URL opens once after the dialog finishes")
  externalModel.finalizingQuit = true
  externalModel.receive(["event": "open_urls", "urls": ["https://example.test/during-shutdown"]])
  let restartedModel = BrowserModel(); restartedModel.drainExternalURLs()
  check(restartedModel.current?.url == "https://example.test/during-shutdown", "an external URL received during final shutdown survives the next startup")
 }
}
