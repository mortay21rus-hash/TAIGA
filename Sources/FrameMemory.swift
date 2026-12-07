import Foundation
import CoreFoundation

private let frameMemoryActivityScript = Bundle.main.url(forResource: "memory-activity", withExtension: "js")
 .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

extension BrowserModel {
 func frameMemoryActivity(_ tab: BrowserTab) async throws -> (PageActivity, ScrollPosition?) {
  let instance = tab.instance, owner = profile, revision = tab.documentRevision, url = tab.url
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: .seconds(3))
  let group = "taiga-frame-memory-" + UUID().uuidString
  var ownedSessions: [String] = [], inspectedSessions: Set<String?> = []
  func ownedBrowser() -> Bool {
   tab.live && tab.instance == instance && profile == owner && !isTransitioning &&
    pageForControl(tab.id) === tab && closeCoordinator.intents[instance] == nil
  }
  func current() -> Bool { ownedBrowser() && tab.documentRevision == revision && tab.url == url }
  func validate() throws {
   guard current(), clock.now < deadline else { throw BrowserFailure(message: "Страница изменилась во время проверки памяти") }
  }
  func rpc(_ method: String, _ parameters: [String: Any] = [:], session: String? = nil) async throws -> [String: Any] {
   try validate()
   let duration = clock.now.duration(to: deadline).components
   let remaining = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
   let value = try await devtools(tab.id, method, parameters, sessionID: session, timeout: min(1.5, remaining))
   try validate(); return value
  }
  func positive(_ value: Any?) -> Int? {
   guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
    let result = Int(exactly: number.doubleValue), result > 0 else { return nil }
   return result
  }
  func object(_ response: [String: Any]) throws -> String {
   guard response["exceptionDetails"] == nil,
    let id = (response["result"] as? [String: Any])?["objectId"] as? String else {
    throw BrowserFailure(message: "Контекст страницы недоступен")
   }
   return id
  }
  func value(_ response: [String: Any]) throws -> [String: Any] {
   guard response["exceptionDetails"] == nil,
    let result = (response["result"] as? [String: Any])?["value"] as? [String: Any] else {
    throw BrowserFailure(message: "Проверка документа недоступна")
   }
   return result
  }
  func allowsNotifications(context: Int, session: String?) async throws -> Bool {
   let notification = try value(await rpc("Runtime.evaluate", ["contextId": context, "returnByValue": true,
    "expression": "({granted:globalThis.Notification?.permission === 'granted'})"], session: session))
   guard let granted = notification["granted"] as? Bool else {
    throw BrowserFailure(message: "Разрешение на уведомления недоступно")
   }
   return granted
  }
  func carriesLiveUpdates(context: Int, session: String?) async throws -> Bool {
   for (name, closed) in [("WebSocket", 3), ("EventSource", 2)] {
    let prototype = try object(await rpc("Runtime.evaluate", ["contextId": context, "objectGroup": group,
     "expression": """
      (() => {
       const constructor = globalThis.\(name);
       if (typeof constructor !== 'function' || !Function.prototype.toString.call(constructor).includes('[native code]'))
        throw new Error('Live update state unavailable');
       return constructor.prototype;
      })()
      """], session: session))
    let reply = try await rpc("Runtime.queryObjects", ["prototypeObjectId": prototype, "objectGroup": group], session: session)
    guard let instances = (reply["objects"] as? [String: Any])?["objectId"] as? String else {
     throw BrowserFailure(message: "Состояние фоновых соединений недоступно")
    }
    let state = try value(await rpc("Runtime.callFunctionOn", ["objectId": instances, "objectGroup": group,
     "arguments": [["objectId": prototype], ["value": closed]], "returnByValue": true, "functionDeclaration": """
      function(prototype, closed) {
       const read = Object.getOwnPropertyDescriptor(prototype, 'readyState')?.get;
       if (typeof read !== 'function' || !Function.prototype.toString.call(read).includes('[native code]'))
        throw new Error('Live update getter unavailable');
       return {active:this.length > 1000 || Array.prototype.some.call(this, socket => Reflect.apply(read, socket, []) !== closed)};
      }
      """], session: session))
    guard let active = state["active"] as? Bool else { throw BrowserFailure(message: "Фоновые обновления не распознаны") }
    if active { return true }
   }
   return false
  }
  func cleanup() {
   guard ownedBrowser() else { return }
   // Best-effort releases do not need a response. Dispatch all of them while
   // ownership is unchanged, without extending the inspection by one timeout
   // per session. A navigation still permits cleanup of this browser's objects.
   func send(_ method: String, _ parameters: [String: Any], session: String? = nil) {
    guard let data = try? JSONSerialization.data(withJSONObject: parameters),
     let json = String(data: data, encoding: .utf8) else { return }
    let request = nextDevToolsRequest()
    if let session { TAEngineDevToolsSession(tab.id, request, session, method, json) }
    else { TAEngineDevTools(tab.id, request, method, json) }
   }
   for session in inspectedSessions {
    send("Runtime.releaseObjectGroup", ["objectGroup": group], session: session)
   }
   for session in ownedSessions.reversed() {
    send("Target.detachFromTarget", ["sessionId": session])
   }
  }
  do {
   let native = try await rpc("TAIGA.memoryFrames", ["url": url])
   guard let snapshot = MemoryFrameSnapshot(native), let script = frameMemoryActivityScript else {
    throw BrowserFailure(message: "Полное дерево страницы недоступно")
   }
   guard !snapshot.freezeOnly || engine.features.dynamicFrameFreeze else {
    throw BrowserFailure(message: "Движок не подтвердил безопасную заморозку вложенных страниц")
   }
   let ids = Set(snapshot.frames.map(\.id))
   let parents = Dictionary(uniqueKeysWithValues: snapshot.frames.map { ($0.id, $0.parent) })
   func depth(_ id: String) -> Int {
    var count = 0, item = id
    while let entry = parents[item], let parent = entry { count += 1; item = parent }
    return count
   }
   func belongs(_ id: String, to ancestor: String) -> Bool {
    var item = id
    while item != ancestor {
     guard let entry = parents[item], let parent = entry else { return false }
     item = parent
    }
    return true
   }
   // Missing local frame-tree entries may still be legitimate closed-shadow
   // frames. The native set is authoritative; try their exact IDs in the root
   // renderer unless a separately scoped OOP target supplies a nearer session.
   var endpoints: [String: String] = [:]
   if snapshot.frames.count > 1 {
    let info = try await rpc("Target.getTargetInfo")
    guard let context = (info["targetInfo"] as? [String: Any])?["browserContextId"] as? String else {
     throw BrowserFailure(message: "Профиль вложенной страницы недоступен")
    }
    let targets = try await rpc("Target.getTargets", ["filter": [["type": "iframe", "exclude": false], ["exclude": true]]])
    guard let list = targets["targetInfos"] as? [[String: Any]] else { throw BrowserFailure(message: "Список вложенных страниц недоступен") }
    let children = list.filter { row in
     row["type"] as? String == "iframe" && (row["parentFrameId"] as? String).map(ids.contains) == true
    }.sorted { depth($0["parentFrameId"] as? String ?? "") < depth($1["parentFrameId"] as? String ?? "") }
    guard children.count < 32 else { throw BrowserFailure(message: "Слишком много вложенных страниц") }
    for target in children {
     guard target["browserContextId"] as? String == context, let targetID = target["targetId"] as? String else {
      throw BrowserFailure(message: "Вложенная страница принадлежит другому профилю")
     }
     let attached = try await rpc("Target.attachToTarget", ["targetId": targetID, "flatten": true])
     guard let session = attached["sessionId"] as? String else { throw BrowserFailure(message: "Вложенная страница не подключена") }
     ownedSessions.append(session)
     let tree = try await rpc("Page.getFrameTree", session: session)
     guard let frame = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any],
      let root = frame["id"] as? String, ids.contains(root), root != snapshot.root,
      let parent = frame["parentId"] as? String, (parents[root] ?? nil) == parent else {
      throw BrowserFailure(message: "Дерево вложенных страниц изменилось")
     }
     for id in ids where belongs(id, to: root) { endpoints[id] = session }
    }
   }
   inspectedSessions = Set(endpoints.values.map { Optional($0) }); inspectedSessions.insert(nil)
   for session in inspectedSessions {
    _ = try await rpc("Runtime.enable", session: session)
    _ = try await rpc("WebAudio.disable", session: session)
   }
   tab.audioContexts.removeAll()
   for session in inspectedSessions { _ = try await rpc("WebAudio.enable", session: session) }
   var activity = PageActivity(embedded: snapshot.frames.count > 1, retainDocument: snapshot.freezeOnly)
   var position: ScrollPosition?, remainingNodes = 20000
   let ordered = snapshot.frames.sorted { depth($0.id) < depth($1.id) }
   struct Document {
    let frame: String; let session: String?; let isolated: Int; let main: Int
    let object: String; let backendNode: Int
   }
   var documents: [Document] = []
   var hasOpaqueComponents = false
   func inspect(_ document: Document, verifyClosedRoots: Bool) async throws {
    func limit() throws -> Int {
     guard remainingNodes > 0 else { throw BrowserFailure(message: "Документ слишком велик для безопасной выгрузки") }
     return min(10000, remainingNodes)
    }
    func merge(_ response: [String: Any], limit: Int) throws {
     let result = try value(response)
     guard result["ready"] as? String == "complete", let nodes = result["nodes"] as? Int,
      nodes >= 0, nodes <= limit + 1, let opaqueComponents = result["opaqueComponents"] as? Bool else {
      throw BrowserFailure(message: "Вложенная страница ещё меняется")
     }
     remainingNodes -= nodes
     activity.media = activity.media || result["media"] as? Bool != false || result["opaque"] as? Bool != false
     activity.forms = activity.forms || result["forms"] as? Bool != false
     activity.beforeUnload = activity.beforeUnload || result["beforeUnload"] as? Bool != false
     activity.dormantMedia = activity.dormantMedia || result["dormantMedia"] as? Bool != false
     hasOpaqueComponents = hasOpaqueComponents || opaqueComponents
     if document.frame == snapshot.root {
      guard result["url"] as? String == url, let x = result["x"] as? Double, let y = result["y"] as? Double,
       x.isFinite, y.isFinite else { throw BrowserFailure(message: "Адрес страницы изменился") }
      position = .init(url: url, x: x, y: y)
     }
    }
    let count = try limit()
    try merge(await rpc("Runtime.evaluate", ["expression": "(\(script))({inspectFrames:true,nodeLimit:\(count)})",
     "contextId": document.isolated, "objectGroup": group, "returnByValue": true], session: document.session), limit: count)
    if verifyClosedRoots && !protected() {
     let nativeDOM = try await rpc("DOM.describeNode", ["objectId": document.object, "depth": -1, "pierce": true], session: document.session)
     guard let dom = MemoryDOMSnapshot(nativeDOM, document: document.backendNode) else {
      throw BrowserFailure(message: "Полная структура документа недоступна")
     }
     // Resolve only roots belonging to this document, in its isolated world.
     // No closed component is exposed to the website or altered for inspection.
     for backend in dom.closedShadowRoots {
      let resolved = try await rpc("DOM.resolveNode", ["backendNodeId": backend, "executionContextId": document.isolated,
       "objectGroup": group], session: document.session)
      guard let remote = (resolved["object"] as? [String: Any])?["objectId"] as? String else {
       throw BrowserFailure(message: "Закрытый компонент страницы недоступен")
      }
      let description = try await rpc("DOM.describeNode", ["objectId": remote, "depth": 0], session: document.session)
      guard let node = description["node"] as? [String: Any], positive(node["backendNodeId"]) == backend,
       node["shadowRootType"] as? String == "closed" else {
       throw BrowserFailure(message: "Закрытый компонент страницы изменился")
      }
      let count = try limit()
      try merge(await rpc("Runtime.callFunctionOn", ["objectId": remote, "objectGroup": group, "returnByValue": true,
       "functionDeclaration": "function(){return (\(script))({root:this,inspectFrames:true,nodeLimit:\(count)})}"],
       session: document.session), limit: count)
      if protected() { break }
     }
    }
   }
   func protected() -> Bool { activity.media || activity.forms || activity.beforeUnload || activity.webRTC || activity.liveUpdates || !tab.audioContexts.isEmpty }
   for frame in ordered {
    let session = endpoints[frame.id]
    let world = try await rpc("Page.createIsolatedWorld", ["frameId": frame.id, "worldName": "TAIGA Memory"], session: session)
    guard let isolated = positive(world["executionContextId"]) else { throw BrowserFailure(message: "Изолированная проверка недоступна") }
    let contextDeadline = min(deadline, clock.now.advanced(by: .seconds(1)))
    while tab.memoryFrameContexts.contextID(frame: frame.id, sessionID: session) == nil && clock.now < contextDeadline {
     try await Task.sleep(for: .milliseconds(10)); try validate()
    }
    guard let main = tab.memoryFrameContexts.contextID(frame: frame.id, sessionID: session) else {
     throw BrowserFailure(message: "Основной контекст вложенной страницы недоступен")
    }
    func documentNode(_ context: Int) async throws -> (id: Int, object: String) {
     let remote = try object(await rpc("Runtime.evaluate", ["expression": "document", "contextId": context, "objectGroup": group], session: session))
     let node = try await rpc("DOM.describeNode", ["objectId": remote, "depth": 0], session: session)
     guard let id = positive((node["node"] as? [String: Any])?["backendNodeId"]) else { throw BrowserFailure(message: "Документ не распознан") }
     return (id, remote)
    }
    let isolatedDocument = try await documentNode(isolated)
    guard isolatedDocument.id == (try await documentNode(main)).id else { throw BrowserFailure(message: "Контекст страницы устарел") }
    let document = Document(frame: frame.id, session: session, isolated: isolated, main: main,
                            object: isolatedDocument.object, backendNode: isolatedDocument.id)
    if try await allowsNotifications(context: isolated, session: session) {
     activity.liveUpdates = true; break
    }
    documents.append(document); try await inspect(document, verifyClosedRoots: false)
    if protected() { break }
    let window = try object(await rpc("Runtime.evaluate", ["expression": "window", "contextId": main, "objectGroup": group], session: session))
    let listeners = try await rpc("DOMDebugger.getEventListeners", ["objectId": window], session: session)
    guard let entries = listeners["listeners"] as? [[String: Any]] else { throw BrowserFailure(message: "Проверка обработчиков недоступна") }
    activity.beforeUnload = activity.beforeUnload || entries.contains { $0["type"] as? String == "beforeunload" }
    activity.retainDocument = activity.retainDocument || (engine.features.lifecycleHandlerFreeze &&
      entries.contains { ["pagehide", "unload"].contains($0["type"] as? String ?? "") })
    if protected() { break }
    let prototype = try object(await rpc("Runtime.evaluate", ["contextId": main, "objectGroup": group, "expression": #"""
      (() => {
       const constructor=globalThis.RTCPeerConnection;
       if(typeof constructor!=='function') throw Error('RTC realm unavailable');
       const source=Function.prototype.toString.call(constructor);
       if(!/^function RTCPeerConnection\(/.test(source)||!source.includes('[native code]')) throw Error('RTC realm unavailable');
       return constructor.prototype;
      })()
      """#], session: session))
    let peersReply = try await rpc("Runtime.queryObjects", ["prototypeObjectId": prototype, "objectGroup": group], session: session)
    guard let peers = (peersReply["objects"] as? [String: Any])?["objectId"] as? String else { throw BrowserFailure(message: "Проверка соединений недоступна") }
    let state = try value(await rpc("Runtime.callFunctionOn", ["objectId": peers, "objectGroup": group,
     "arguments": [["objectId": prototype]], "returnByValue": true, "functionDeclaration": """
      function(prototype) {
       const get=Object.getOwnPropertyDescriptor(prototype,'connectionState')?.get;
       if(typeof get!=='function'||!Function.prototype.toString.call(get).includes('[native code]')) throw Error('RTC getter unavailable');
       const historyState=Object.getOwnPropertyDescriptor(History.prototype,'state').get;
       return {webRTC:this.length>1000||Array.prototype.some.call(this,p=>Reflect.apply(get,p,[])!=='closed'),
         historyState:Reflect.apply(historyState,history,[])!==null};
      }
      """], session: session))
    guard let rtc = state["webRTC"] as? Bool, let history = state["historyState"] as? Bool else { throw BrowserFailure(message: "Состояние соединений не распознано") }
    activity.webRTC = activity.webRTC || rtc; activity.historyState = activity.historyState || history
    if !protected() { activity.liveUpdates = try await carriesLiveUpdates(context: main, session: session) }
    if protected() { break }
   }
   if !protected() {
    guard documents.count == snapshot.frames.count else { throw BrowserFailure(message: "Проверены не все вложенные страницы") }
    // Verify the complete DOM once, after the asynchronous activity checks.
    for document in documents { try await inspect(document, verifyClosedRoots: true); if protected() { break } }
   }
   if hasOpaqueComponents { activity.retainDocument = true }
   activity.webAudio = !tab.audioContexts.isEmpty
   if snapshot.frames.count > 1 && activity.dormantMedia { activity.media = true }
   if !protected() && !activity.webAudio {
    for document in documents {
     let reply = try await rpc("TAIGA.flushMemoryState", ["frameProof": snapshot.proof, "frameId": document.frame])
     guard reply["flushed"] as? Bool == true else { throw BrowserFailure(message: "Состояние страницы ещё не сохранено") }
     if protected() { break }
    }
    activity.webAudio = !tab.audioContexts.isEmpty
    if !protected() && !activity.webAudio { activity.frameProof = snapshot.proof }
   }
   try validate(); cleanup()
   return (activity, protected() || activity.webAudio ? nil : position)
  } catch { cleanup(); throw error }
 }
}
