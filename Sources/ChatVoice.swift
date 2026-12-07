import Foundation

enum ChatVoiceState: String { case idle, starting, requested, active, loginRequired, microphoneDenied, draft, unavailable, timedOut }
extension BrowserModel {
 func cancelVoiceAttempt() {
  chatVoiceRequest = UUID(); chatVoiceTask?.cancel(); chatVoiceTask = nil
  chatVoiceStatus = chatCapturing ? .active : .idle
 }
 func startChatVoice() {
  cancelVoiceAttempt()
  guard panelLive, chatOpen, !chatCapturing,
        let url = Bundle.main.url(forResource: "chatgpt-voice", withExtension: "js"), let script = try? String(contentsOf: url, encoding: .utf8) else { return }
  guard let temporaryURL = Bundle.main.url(forResource: "chatgpt-temporary", withExtension: "js"),
        let temporaryScript = try? String(contentsOf: temporaryURL, encoding: .utf8) else { return }
  chatInMiniApp = true; coordinator?.layout()
  let request = chatVoiceRequest, owner = profile, generation = panelGeneration, id = "panel-\(profile)"
  chatVoiceStatus = .starting
  chatVoiceTask = Task { [weak self] in
   guard let self else { return }
   @MainActor func current() -> Bool { !Task.isCancelled && self.chatVoiceRequest == request && self.profile == owner && self.panelGeneration == generation && self.panelLive && self.chatOpen && !self.closing && !self.isTransitioning }
   let deadline = ProcessInfo.processInfo.systemUptime + 10
   var context: Int?, path: String?
   defer { if self.chatVoiceRequest == request { self.chatVoiceTask = nil } }
   while current() && ProcessInfo.processInfo.systemUptime < deadline {
    do {
     if context == nil {
      let tree = try await self.devtools(id, "Page.getFrameTree", timeout: 1)
      guard current() else { return }
      if let frame = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any], let frameID = frame["id"] as? String, let value = frame["url"] as? String, let page = URL(string: value), page.scheme != "about" {
       guard page.scheme == "https", page.host == "chatgpt.com" else { self.chatVoiceStatus = .loginRequired; return }
       path = page.path
       let world = try await self.devtools(id, "Page.createIsolatedWorld", ["frameId": frameID, "worldName": "TAIGA ChatGPT Voice"], timeout: 1)
       context = world["executionContextId"] as? Int
      }
     }
     if let context, let path, current() {
      let encodedPath = String(decoding: try JSONSerialization.data(withJSONObject: path, options: [.fragmentsAllowed]), as: UTF8.self)
      let expression = "location.pathname !== \(encodedPath) ? ({status:'navigated'}) : ((\(temporaryScript)).active ? (\(script)) : ({status:'temporaryRequired'}))"
      let reply = try await self.devtools(id, "Runtime.evaluate", ["expression": expression, "contextId": context, "returnByValue": true, "userGesture": true], timeout: 1)
      guard current() else { return }
      let result = (reply["result"] as? [String: Any])?["value"] as? [String: Any]
      switch result?["status"] as? String {
      case "clicked":
       self.chatVoiceStatus = self.chatCapturing ? .active : .requested
       if self.chatVoiceStatus == .requested {
        let denied = await self.chatMicrophoneDenied(id, context: context)
        if current(), self.chatVoiceStatus == .requested, !self.chatCapturing {
         self.chatVoiceStatus = denied ? .microphoneDenied : .timedOut
        }
       }
       return
      case "active": self.chatVoiceStatus = .active; return
      case "draft": self.chatVoiceStatus = .draft; self.status = "В ChatGPT есть набранный текст. Сначала закончи его или открой голос вручную."; return
      case "login", "wrongOrigin": self.chatVoiceStatus = .loginRequired; return
      case "temporaryRequired":
       break // Wait for the temporary-chat UI; never start voice in a regular chat.
      case "navigated": self.chatVoiceStatus = .idle; return
      default: break
      }
     }
    } catch {
     // A destroyed bound execution context must never rebind to a new page.
     if context != nil { if current() { self.chatVoiceStatus = .unavailable }; return }
    }
    try? await Task.sleep(for: .milliseconds(200))
   }
   if current() { self.chatVoiceStatus = .unavailable; self.status = "Голосовая кнопка ChatGPT пока недоступна. Открой её в панели после входа." }
  }
 }
 private func chatMicrophoneDenied(_ tab: String, context: Int) async -> Bool {
  let script = """
  (async () => {
   if (location.origin !== 'https://chatgpt.com') return false;
   const permission = await navigator.permissions.query({name: 'microphone'});
   if (permission.state === 'denied') return true;
   return new Promise(resolve => {
    const observer = new AbortController();
    const timer = setTimeout(() => finish(false), 55_000);
    function finish(denied) {
     clearTimeout(timer);
     observer.abort();
     resolve(denied);
    }
    permission.addEventListener('change', () => {
     if (permission.state === 'denied') finish(true);
    }, {signal: observer.signal});
   });
  })()
  """
  let reply = try? await devtools(tab, "Runtime.evaluate", ["expression": script, "contextId": context,
   "returnByValue": true, "awaitPromise": true], timeout: 60)
  return (reply?["result"] as? [String: Any])?["value"] as? Bool == true
 }
}
