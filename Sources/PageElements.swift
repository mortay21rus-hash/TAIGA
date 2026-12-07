import AppKit
import CoreFoundation
import CryptoKit

struct BrowserElement {
 let frame: BrowserFrameDocument
 let backendID: Int
 let role: String
 let name: String
 let nameDigest: SHA256.Digest
 let enabled: Bool
 let editable: Bool
 let states: [String: Any]

 private static let interactive: Set<String> = [
  "button", "link", "textbox", "searchbox", "combobox", "spinbutton", "checkbox", "radio", "switch",
  "tab", "option", "menuitem", "menuitemcheckbox", "menuitemradio", "slider", "treeitem", "disclosuretriangle",
 ]

 init?(_ node: [String: Any], frame: BrowserFrameDocument) {
  guard node["ignored"] as? Bool != true, let backendID = node["backendDOMNodeId"] as? Int, backendID > 0,
        let role = (node["role"] as? [String: Any])?["value"] as? String else { return nil }
  var properties: [String: Any] = [:]
  for property in node["properties"] as? [[String: Any]] ?? [] {
   if let key = property["name"] as? String { properties[key] = (property["value"] as? [String: Any])?["value"] }
  }
  let kind = role.lowercased()
  guard Self.interactive.contains(kind) || (properties["focusable"] as? Bool == true &&
        !["rootwebarea", "webarea", "iframe", "document"].contains(kind)) else { return nil }
  self.frame = frame
  self.backendID = backendID
  self.role = role
  let label = (node["name"] as? [String: Any])?["value"] as? String ?? ""
  name = String(label.prefix(512))
  nameDigest = SHA256.hash(data: Data(label.utf8))
  enabled = properties["disabled"] as? Bool != true
  editable = properties["readonly"] as? Bool != true && (properties["editable"] != nil ||
   ["textbox", "searchbox", "spinbutton"].contains(kind))
  states = properties.filter { key, value in
   ["checked", "pressed", "selected", "expanded", "focused"].contains(key) &&
    (value is Bool || ["true", "false", "mixed"].contains(value as? String ?? ""))
  }
 }
}

struct BrowserElementSnapshot {
 let id = UUID().uuidString
 let created = ContinuousClock.now
 let profile: String
 let engineGeneration: String
 let revision: UUID?
 let frames: [String: BrowserFrameDocument]
 let elements: [String: BrowserElement]
}

private enum PageSelect {
 static let script = Bundle.main.url(forResource: "page-select", withExtension: "js")
  .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
}

extension BrowserModel {
 private func validateElementPage(_ instance: BrowserInstance, profile owner: String, generation: String, revision: UUID?) throws {
  guard profile == owner, engineControlGeneration == generation, pageForControl(instance.id)?.navigationRevision == revision,
        liveInstances.contains(instance), closeCoordinator.intents[instance] == nil, !isTransitioning, !closing else {
   throw BrowserFailure(message: "Страница изменилась. Получи новый список элементов.")
  }
 }

 func elementsCommand(tab id: String, _ arguments: [String: Any]) async throws -> Any {
  let operation = arguments["operation"] as? String ?? "list"
  guard arguments["operation"] == nil || arguments["operation"] is String,
        ["list", "click", "fill", "options", "select"].contains(operation),
        pageForControl(id) != nil || (panelLive && id == chatPanelInstance.id) else {
   throw BrowserFailure(message: "Нужна открытая страница и действие list, click, fill, options или select.")
  }
  if operation == "list" {
   guard Set(arguments.keys).isSubset(of: ["operation", "name", "role"]),
         arguments.values.allSatisfy({ (($0 as? String)?.utf8.count ?? Int.max) <= 512 }) else {
    throw BrowserFailure(message: "Укажи строковый фильтр name или role.")
   }
   return try await listElements(id, name: arguments["name"] as? String, role: arguments["role"] as? String)
  }
  let keys = Set(arguments.keys), common: Set<String> = ["operation", "snapshot", "ref"]
  guard common.isSubset(of: keys), let token = arguments["snapshot"] as? String,
        let ref = arguments["ref"] as? String,
        let instance = liveInstances.first(where: { $0.id == id }), let snapshot = elementSnapshots[instance],
        snapshot.id == token, let element = snapshot.elements[ref] else {
   throw BrowserFailure(message: "Нужна ссылка из последнего списка элементов этой страницы.")
  }
  let text = arguments["text"] as? String
  var selectRequest: [String: Any]?
  switch operation {
  case "fill":
   guard keys == common.union(["text"]), let text, text.utf8.count <= 65_536, element.editable else {
    throw BrowserFailure(message: "Для ввода выбери текстовое поле и передай текст до 64 КБ.")
   }
  case "options", "select":
   let reading = operation == "options"
   let optionSnapshot = arguments["optionSnapshot"] as? String
   guard keys.isSubset(of: common.union(reading ? ["optionSnapshot", "offset"] : ["optionSnapshot", "choices"])),
         arguments["optionSnapshot"] == nil || optionSnapshot.flatMap(UUID.init(uuidString:)) != nil else {
    throw BrowserFailure(message: "Нужна ссылка optionSnapshot из списка вариантов.")
   }
   var request: [String: Any] = ["operation": operation, "snapshot": token]
   request["optionSnapshot"] = optionSnapshot
   if reading {
    var offset = 0
    if let raw = arguments["offset"] {
     guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           let index = Int(exactly: number.doubleValue), (0...Int(Int32.max)).contains(index) else {
      throw BrowserFailure(message: "Укажи неотрицательное целое смещение списка.")
     }
     offset = index
    }
    request["offset"] = offset
    request["nextID"] = UUID().uuidString
   } else {
    guard optionSnapshot != nil, let choices = arguments["choices"] as? [String], choices.count <= 4096,
          choices.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 40 }), Set(choices).count == choices.count else {
     throw BrowserFailure(message: "Передай optionSnapshot и уникальные ссылки на варианты из списка.")
    }
    request["choices"] = choices
   }
   selectRequest = request
  default:
   guard keys == common else { throw BrowserFailure(message: "Для нажатия нужны только snapshot и ref.") }
  }
  guard elementInputInFlight.insert(instance).inserted else {
   throw BrowserFailure(message: "Дождись завершения предыдущего действия на этой странице.")
  }
  defer { elementInputInFlight.remove(instance) }
  var reply = try await operateElement(instance, snapshot: snapshot, element: element, text: text, selectRequest: selectRequest)
  reply["performed"] = true
  reply["operation"] = operation
  reply["ref"] = ref
  return reply
 }

 private func listElements(_ id: String, name: String?, role: String?) async throws -> Any {
  try await preparePageForControl(id)
  guard let instance = liveInstances.first(where: { $0.id == id }) else { throw BrowserFailure(message: "Страница ещё открывается.") }
  let owner = profile, generation = engineControlGeneration, revision = pageForControl(id)?.navigationRevision
  func validate() throws {
   try validateElementPage(instance, profile: owner, generation: generation, revision: revision)
   guard !elementInputInFlight.contains(instance) else { throw BrowserFailure(message: "Дождись завершения действия на странице.") }
  }
  try validate()
  let rootID: String?, frames: [BrowserFrameDocument]
  let tab = pageForControl(id)
  if let tab {
   (rootID, frames) = try await frameDocuments(tab, includeNonWebDocuments: true, timeout: 3, validate: validate)
  } else {
   let response = try await devtools(id, "Page.getFrameTree", timeout: 3)
   try validate()
   frames = BrowserFrameDocument.tree(response["frameTree"] as? [String: Any] ?? [:], sessionID: nil)
   rootID = frames.first?.frameID
  }
  guard let rootID else { throw BrowserFailure(message: "Страница ещё открывается.") }
  let ordered = frames.filter { $0.frameID == rootID } + frames.filter { $0.frameID != rootID }
  let deadline = ContinuousClock.now + .seconds(12)
  var elements: [String: BrowserElement] = [:], rows: [[String: Any]] = []
  var inspected = 0, limitReached = false
  for frame in ordered {
   if limitReached || ContinuousClock.now >= deadline { break }
   guard frame.loaderID != nil else { continue }
   let reply = try? await devtools(id, "Accessibility.getFullAXTree", ["frameId": frame.frameID], sessionID: frame.sessionID, timeout: 2)
   try validate()
   guard let nodes = reply?["nodes"] as? [[String: Any]] else { continue }
   inspected += 1
   var seen: Set<Int> = []
   for node in nodes {
    guard let element = BrowserElement(node, frame: frame), seen.insert(element.backendID).inserted,
          role == nil || element.role.caseInsensitiveCompare(role ?? "") == .orderedSame,
          name?.isEmpty != false || element.name.localizedCaseInsensitiveContains(name ?? "") else { continue }
    if rows.count == 160 { limitReached = true; break }
    let ref = "e\(rows.count + 1)"
    elements[ref] = element
    var row: [String: Any] = ["ref":ref, "role":element.role, "name":String(element.name.prefix(180)),
                              "frame":frame.frameID, "enabled":element.enabled, "editable":element.editable]
    if !element.states.isEmpty { row["state"] = element.states }
    rows.append(row)
   }
  }
  guard inspected > 0 else { throw BrowserFailure(message: "Страница не вернула список элементов.") }
  let snapshot = BrowserElementSnapshot(profile: owner, engineGeneration: generation, revision: revision,
   frames: Dictionary(uniqueKeysWithValues: frames.map { ($0.frameID, $0) }), elements: elements)
  let live = Set(liveInstances)
  elementSnapshots = elementSnapshots.filter { live.contains($0.key) && $0.value.engineGeneration == generation }
  if elementSnapshots[instance] == nil, elementSnapshots.count >= 8,
     let oldest = elementSnapshots.min(by: { $0.value.created < $1.value.created })?.key {
   elementSnapshots.removeValue(forKey: oldest)
  }
  elementSnapshots[instance] = snapshot
  return ["snapshot": snapshot.id, "tab": id, "elements": rows, "mainFrame": rootID,
          "framesInspected": inspected, "partial": tab == nil || inspected < frames.count || limitReached] as [String: Any]
 }

 private func operateElement(_ instance: BrowserInstance, snapshot: BrowserElementSnapshot,
                             element: BrowserElement, text: String?, selectRequest: [String: Any]?) async throws -> [String: Any] {
  let id = instance.id, frame = element.frame, session = frame.sessionID
  let readingOptions = selectRequest?["operation"] as? String == "options"
  func validate() throws {
   try validateElementPage(instance, profile: snapshot.profile, generation: snapshot.engineGeneration, revision: snapshot.revision)
   guard elementSnapshots[instance]?.id == snapshot.id, nativeSheet == nil, coordinator?.hasAttachedSheet != true else {
    throw BrowserFailure(message: "Список элементов сменился или открыто диалоговое окно.")
   }
  }
  func invoke(_ method: String, _ params: [String: Any] = [:], session target: String? = nil) async throws -> [String: Any] {
   try validate()
   let result = try await devtools(id, method, params, sessionID: target, timeout: 3)
   try validate()
   return result
  }
  func objectCall(_ object: String, _ script: String, group: String, byValue: Bool = true,
                  argument: [String: Any]? = nil) async throws -> [String: Any] {
   var params: [String: Any] = ["objectId":object, "functionDeclaration":script, "objectGroup":group, "returnByValue":byValue]
   if let argument { params["arguments"] = [["value": argument]] }
   let call = try await invoke("Runtime.callFunctionOn", params, session: session)
   guard call["exceptionDetails"] == nil, let reply = call["result"] as? [String: Any] else {
    throw BrowserFailure(message: "Элемент больше недоступен.")
   }
   return reply
  }
  try validate()
  try await preparePageForControl(id)
  if !readingOptions { try await preparePointerInput(id) }
  let tree = try await invoke("Page.getFrameTree", session: session)
  guard BrowserFrameDocument.tree(tree["frameTree"] as? [String: Any] ?? [:], sessionID: session).contains(where: {
   $0.frameID == frame.frameID && $0.loaderID == frame.loaderID
  }) else { throw BrowserFailure(message: "Встроенная страница изменилась. Получи новый список элементов.") }
  let target = ["backendNodeId": element.backendID]
  let accessibility = try await invoke("Accessibility.getPartialAXTree", ["backendNodeId":element.backendID, "fetchRelatives":false], session: session)
  guard let node = (accessibility["nodes"] as? [[String: Any]])?.first(where: { $0["backendDOMNodeId"] as? Int == element.backendID }),
        let current = BrowserElement(node, frame: frame), current.backendID == element.backendID,
        current.enabled, current.role == element.role, current.nameDigest == element.nameDigest,
        text == nil || current.editable else { throw BrowserFailure(message: "Элемент изменился или недоступен. Обнови список.") }

  let world = try await invoke("Page.createIsolatedWorld", ["frameId":frame.frameID, "worldName":"TAIGA Page Elements"], session: session)
  guard let context = world["executionContextId"] as? Int else { throw BrowserFailure(message: "Элемент больше недоступен.") }
  let group = "taiga-elements-" + UUID().uuidString
  defer {
   if liveInstances.contains(instance) {
    Task { [weak self] in
     guard self?.liveInstances.contains(instance) == true else { return }
     _ = try? await self?.devtools(id, "Runtime.releaseObjectGroup", ["objectGroup":group], sessionID: session, timeout: 2)
    }
   }
  }
  let resolved = try await invoke("DOM.resolveNode", ["backendNodeId":element.backendID,
   "executionContextId":context, "objectGroup":group], session: session)
  guard let object = (resolved["object"] as? [String: Any])?["objectId"] as? String else {
   throw BrowserFailure(message: "Страница удалила элемент.")
  }

  func runSelect(_ request: [String: Any]) async throws -> [String: Any] {
   guard let script = PageSelect.script else { throw BrowserFailure(message: "Модуль выбора вариантов недоступен.") }
   let result = try await objectCall(object, script, group: group, argument: request)
   guard var reply = result["value"] as? [String: Any] else { throw BrowserFailure(message: "Страница не вернула состояние списка.") }
   switch reply.removeValue(forKey: "status") as? String {
   case "ok": return reply
   case "stale": throw BrowserFailure(message: "Варианты списка изменились. Получи список заново.")
   case "disabled": throw BrowserFailure(message: "Выбранный вариант сейчас недоступен.")
   case "cardinality": throw BrowserFailure(message: "Этот список принимает один вариант.")
   default: throw BrowserFailure(message: "Действие доступно для обычного списка HTML select.")
   }
  }
  if readingOptions, let selectRequest { return try await runSelect(selectRequest) }

  _ = try await invoke("DOM.scrollIntoViewIfNeeded", target, session: session)
  let quads = try await invoke("DOM.getContentQuads", target, session: session)
  guard let quad = (quads["quads"] as? [[Double]])?.first(where: { $0.count == 8 }),
        quad.allSatisfy(\.isFinite) else { throw BrowserFailure(message: "Элемент не отображается.") }
  var point = CGPoint(x: (quad[0] + quad[2] + quad[4] + quad[6])/4, y: (quad[1] + quad[3] + quad[5] + quad[7])/4)
  var child = frame, visited: Set<String> = []
  while let parentID = child.parentID {
   guard visited.insert(parentID).inserted, let parent = snapshot.frames[parentID] else {
    throw BrowserFailure(message: "Положение встроенной страницы изменилось.")
   }
   if child.sessionID != parent.sessionID {
    let owner = try await invoke("DOM.getFrameOwner", ["frameId":child.frameID], session: parent.sessionID)
    guard let backendID = owner["backendNodeId"] as? Int else { throw BrowserFailure(message: "Встроенная страница недоступна.") }
    let box = try await invoke("DOM.getBoxModel", ["backendNodeId":backendID], session: parent.sessionID)
    let layout = try await invoke("Page.getLayoutMetrics", session: child.sessionID)
    guard let corners = (box["model"] as? [String: Any])?["content"] as? [Double], corners.count == 8,
          corners.allSatisfy(\.isFinite), let viewport = layout["cssLayoutViewport"] as? [String: Any],
          let width = viewport["clientWidth"] as? Double, let height = viewport["clientHeight"] as? Double,
          width > 0, height > 0, (0...width).contains(point.x), (0...height).contains(point.y) else {
     throw BrowserFailure(message: "Элемент за пределами встроенной страницы.")
    }
    let x = point.x / width, y = point.y / height
    let top = CGPoint(x: corners[0]*(1-x) + corners[2]*x, y: corners[1]*(1-x) + corners[3]*x)
    let bottom = CGPoint(x: corners[6]*(1-x) + corners[4]*x, y: corners[7]*(1-x) + corners[5]*x)
    point = CGPoint(x: top.x*(1-y) + bottom.x*y, y: top.y*(1-y) + bottom.y*y)
   }
   child = parent
  }

  let editable = """
   this instanceof HTMLTextAreaElement ? !this.readOnly && !this.disabled :
   this instanceof HTMLInputElement ? !this.readOnly && !this.disabled &&
    ['text','search','tel','url','email','password','number'].includes(this.type) : this.isContentEditable
   """
  if text != nil {
   let result = try await objectCall(object, "function(){ return this.isConnected && (\(editable)); }", group: group)
   guard result["value"] as? Bool == true else { throw BrowserFailure(message: "Это поле не принимает обычный текст.") }
  }
  let probe = try await objectCall(object, """
   function() {
    if (!(this instanceof Element) || !this.isConnected) return null;
    const target = this;
    let hit = false;
    const listen = event => { if (event.isTrusted && event.composedPath().includes(target)) hit = true; };
    target.addEventListener('mousemove', listen, true);
    const stop = () => target.removeEventListener('mousemove', listen, true);
    const timer = setTimeout(stop, 5000);
    return {finish() { clearTimeout(timer); stop(); return hit && target.isConnected && !target.matches(':disabled'); }};
   }
   """, group: group, byValue: false)
  guard let witness = probe["objectId"] as? String else { throw BrowserFailure(message: "Страница удалила элемент.") }
  let position: [String: Any] = ["x":point.x, "y":point.y]
  _ = try await invoke("Input.dispatchMouseEvent", position.merging(["type":"mouseMoved"]) { _, value in value })
  let hit = try await objectCall(witness, "function(){ return this.finish(); }", group: group)
  guard hit["value"] as? Bool == true else { throw BrowserFailure(message: "Элемент перекрыт или сместился. Обнови список.") }
  defer { if id == selected { coordinator?.pageBackdrop.refresh() } }
  if let selectRequest { return try await runSelect(selectRequest) }
  let click = position.merging(["button":"left", "clickCount":1]) { _, value in value }
  let press = click.merging(["type":"mousePressed", "buttons":1]) { _, value in value }
  let release = click.merging(["type":"mouseReleased"]) { _, value in value }
  try validate()
  do {
   _ = try await devtools(id, "Input.dispatchMouseEvent", press, timeout: 3)
  } catch {
   if liveInstances.contains(instance) {
    _ = try? await devtools(id, "Input.dispatchMouseEvent", release, timeout: 2)
   }
   throw error
  }
  // Press or release may perform the requested navigation. Release the same
  // live browser's button even when the old document has already gone away.
  if liveInstances.contains(instance) {
   _ = try await devtools(id, "Input.dispatchMouseEvent", release, timeout: 3)
  }
  if let text {
   func checkFocus() async throws {
    let result = try await objectCall(object, "function(){ return this.isConnected && this.getRootNode().activeElement === this && (\(editable)); }", group: group)
    guard result["value"] as? Bool == true else { throw BrowserFailure(message: "Поле ввода потеряло фокус.") }
   }
   func key(_ name: String, code: String, virtual: Int, modifiers: Int = 0, commands: [String] = []) async throws {
    let fields: [String: Any] = ["key":name, "code":code, "windowsVirtualKeyCode":virtual, "modifiers":modifiers]
    _ = try await invoke("Input.dispatchKeyEvent", fields.merging(["type":"rawKeyDown","commands":commands]) { _, value in value }, session: session)
    _ = try await invoke("Input.dispatchKeyEvent", fields.merging(["type":"keyUp"]) { _, value in value }, session: session)
   }
   try await checkFocus()
   try await key("a", code: "KeyA", virtual: 65, modifiers: 4, commands: ["SelectAll"])
   try await checkFocus()
   if text.isEmpty { try await key("Backspace", code: "Backspace", virtual: 8) }
   else { _ = try await invoke("Input.insertText", ["text":text], session: session) }
  }
  return [:]
 }
}
