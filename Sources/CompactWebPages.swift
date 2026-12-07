import Foundation

extension BrowserModel {
 func createCompactPage(_ instance: BrowserInstance, url: String) {
  guard synchronizeSessionStorage() else { return }
  compactPageURLs[instance] = url
  // An empty initial URL lets CEF apply the mobile identity before navigation
  // without inserting a committed placeholder into the site's history.
  TAEngineCreate(instance.id, profile, "", instance.generation)
 }
 func prepareCompactPage(_ instance: BrowserInstance) {
  guard let url = compactPageURLs[instance], compactPagePreparing.insert(instance).inserted else { return }
  let owner = profile
  Task { [weak self] in
   guard let self else { return }
   @MainActor func current() -> Bool {
    self.profile == owner && !self.closing && !self.isTransitioning &&
     self.compactPageURLs[instance] == url && self.liveInstances.contains(instance)
   }
   defer { self.compactPagePreparing.remove(instance); if self.compactPageURLs[instance] == url { self.compactPageURLs.removeValue(forKey: instance) } }
   guard current() else { return }
   if instance.id.hasPrefix("miniapp-\(owner)-assistant:") {
    // The preset chat sites use their desktop website at the panel's real width.
    TAEngineNavigate(instance.id, url)
    return
   }
   let version = self.engine.chromiumVersion
   let agent = "Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(version) Mobile Safari/537.36"
   do {
    // ChatGPT keeps its desktop web voice capabilities in the narrow panel.
    if instance.id != "panel-\(owner)" {
     _ = try await self.devtools(instance.id, "Emulation.setUserAgentOverride", ["userAgent": agent, "platform": "Linux armv8l", "userAgentMetadata": ["platform": "Android", "platformVersion": "14.0.0", "architecture": "arm", "model": "", "mobile": true, "formFactors": ["Mobile"]]], timeout: 2)
    }
    guard current() else { return }
    // Zero dimensions preserve the native live viewport while enabling mobile
    // viewport rules. A remembered fixed phone width would break panel resizing.
    _ = try await self.devtools(instance.id, "Emulation.setDeviceMetricsOverride", ["width": 0, "height": 0, "deviceScaleFactor": 0, "mobile": true], timeout: 2)
    guard current() else { return }
    // The panel is compact, but its input device is still a Mac keyboard/mouse.
    _ = try await self.devtools(instance.id, "Emulation.setTouchEmulationEnabled", ["enabled": false], timeout: 2)
   } catch {
    guard current() else { return }
    // A website still opens with its ordinary responsive layout if a mobile
    // protocol capability is unavailable; it must never remain a blank panel.
   }
   guard current() else { return }
   TAEngineNavigate(instance.id, url)
  }
 }
 func installMiniAppKeyboard(_ instance: BrowserInstance) {
  guard let resource = Bundle.main.url(forResource: "miniapp-keyboard", withExtension: "js"),
        let source = try? String(contentsOf: resource, encoding: .utf8) else { return }
  let owner = profile
  Task { [weak self] in
   guard let self, self.profile == owner, !self.closing, !self.isTransitioning,
         self.liveInstances.contains(instance) else { return }
   _ = try? await self.devtools(instance.id, "Runtime.evaluate", ["expression": source, "returnByValue": true])
  }
 }
}
