import AppKit

extension BrowserModel {
 func toggleReader() {}
 var pageInformationIdentity: String { current?.id ?? "" }
}

@MainActor final class TestWindow { func makeKeyAndOrderFront(_ sender: Any?) {} }
@MainActor final class TestInternalPages { func refresh(_ instance: BrowserInstance) {} }
@MainActor final class TestPageBackdrop { func refresh() {} }
@MainActor final class TestTaskManager { func show() {} }
@MainActor final class WindowCoordinator {
 func stopSpeech(tab: String? = nil) {}
 func historyAction() {}
 let window = TestWindow()
 let pageBackdrop = TestPageBackdrop()
 var hiddenWindowSince: Date?
 let internalPages = TestInternalPages()
 let taskManager = TestTaskManager()
 var hasAttachedSheet = false
 func cancelAttachedSheet() {}
 func privateWindowAction() {}
 func openPrivateURL(_ text: String) {}
 func textEditorAction() {}
 func installTextTools(_ instance: BrowserInstance) {}
 func resumeTextTools(_ instance: BrowserInstance) {}
 func receiveTextToolsEvent(_ event: [String: Any]) -> Bool { false }
 func closePrivateWindowsBeforeQuit() -> Bool { false }
 func openFileAction() {}
 func showBrowser(activate: Bool = false) {}
 func showDownloads() {}
 func layout() {}; func updateAppearance() {}; func refreshWallpaper(reload: Bool = false) {}; func showSettings() {}; func showBookmarks() {}; func findAction() {}; func findNextAction() {}; func findPreviousAction() {}; func fullscreenAction() {}; func closeAction() {}
 func updateStartVisibility() {}
 func endPageFullscreen() {}
 func pageFullscreenChanged(_ instance: BrowserInstance, active: Bool) {}
}
@MainActor final class ControlServer {
 init(model: BrowserModel) {}
 func stop() {}
}
extension Notification.Name { static let taigaFocusAddress = Notification.Name("taiga.focusAddress") }
struct EngineCall: Equatable { var id: String; var generation: String = "" }
@MainActor enum TestEngine {
 static var protocolCall: ((String, Int, String, String) -> Void)?
 static var navigationCount: Int32 = 0
 static var closes: [String] = []; static var creates: [EngineCall] = []; static var createURLs: [String] = []; static var navigations: [(id: String, url: String)] = []; static var quitting = false
 static func reset() { closes = []; creates = []; createURLs = []; navigations = []; quitting = false; navigationCount = 0 }
}
@_cdecl("TAEngineCreate") func fakeCreate(_ id: UnsafePointer<CChar>, _ profile: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>, _ generation: UnsafePointer<CChar>) {
 MainActor.assumeIsolated { TestEngine.creates.append(.init(id: String(cString: id), generation: String(cString: generation))); TestEngine.createURLs.append(String(cString: url)) }
}
@_cdecl("TAEngineCreateWithNavigation") func fakeCreateWithNavigation(_ id: UnsafePointer<CChar>, _ profile: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>, _ generation: UnsafePointer<CChar>, _ navigation: UnsafePointer<CChar>) {
 fakeCreate(id, profile, url, generation)
}
@_cdecl("TAEngineCopyNavigation") func fakeCopyNavigation(_ id: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? { nil }
@_cdecl("TAEngineNavigationCount") func fakeNavigationCount(_ id: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>) -> Int32 {
 MainActor.assumeIsolated { TestEngine.navigationCount }
}
@_cdecl("TAEngineClose") func fakeClose(_ id: UnsafePointer<CChar>) { MainActor.assumeIsolated { TestEngine.closes.append(String(cString: id)) } }
@_cdecl("TAEngineStartOfflineTranslation") func fakeStartOfflineTranslation(
 _ id: UnsafePointer<CChar>, _ paths: UnsafePointer<CChar>, _ request: UnsafePointer<CChar>
) -> Bool { false }
@_cdecl("TAEngineCancelOfflineTranslation") func fakeCancelOfflineTranslation(_ id: UnsafePointer<CChar>) {}
@_cdecl("TAEngineQuit") func fakeQuit() { MainActor.assumeIsolated { TestEngine.quitting = true } }
@_cdecl("TAEngineDiscardInactive") func fakeDiscard(_ id: UnsafePointer<CChar>, _ generation: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>, _ entryCount: Int32, _ frameProof: UnsafePointer<CChar>?, _ request: Int32) -> Bool { false }
@_cdecl("TAEngineFreezeInactive") func fakeFreeze(_ id: UnsafePointer<CChar>, _ generation: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>, _ entryCount: Int32, _ frameProof: UnsafePointer<CChar>?, _ request: Int32) -> Bool { false }
@_cdecl("TAEngineWakeDiscarded") func fakeWakeDiscarded(_ id: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>, _ request: Int32) {}
@_cdecl("TAEngineSelect") func fakeSelect(_ id: UnsafePointer<CChar>, _ wakeURL: UnsafePointer<CChar>?, _ wakeRequest: Int32) {}
@_cdecl("TAEngineNavigate") func fakeNavigate(_ id: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>) { MainActor.assumeIsolated { TestEngine.navigations.append((String(cString: id), String(cString: url))) } }
@_cdecl("TAEngineReplaceThreatDomains") func fakeReplaceThreatDomains(_ bytes: UnsafePointer<CChar>?, _ length: Int32) -> Int32 { 0 }
@_cdecl("TAEngineReplaceTrackerDomains") func fakeReplaceTrackerDomains(_ bytes: UnsafePointer<CChar>?, _ length: Int32) -> Int32 { 0 }
@_cdecl("TAEngineClearTrackerDomains") func fakeClearTrackerDomains() {}
@_cdecl("TAEngineCleanLink") func fakeCleanLink(_ url: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? { nil }
@_cdecl("TAEngineClearThreatDomains") func fakeClearThreatDomains() {}
@_cdecl("TAEngineAction") func fakeAction(_ id: UnsafePointer<CChar>, _ action: Int32) {}
@_cdecl("TAEngineCopySearchTemplate") func fakeSearchTemplate(_ profile: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? { nil }
@_cdecl("TAEngineSetSearchProvider") func fakeSearchProvider(_ profile: UnsafePointer<CChar>, _ provider: Int32) {}
@_cdecl("TAEngineSetAudioMuted") func fakeMute(_ id: UnsafePointer<CChar>, _ muted: Bool) {}
@_cdecl("TAEngineDevTools") func fakeDevtools(_ id: UnsafePointer<CChar>, _ request: Int32, _ method: UnsafePointer<CChar>, _ params: UnsafePointer<CChar>) { MainActor.assumeIsolated { TestEngine.protocolCall?(String(cString: id), Int(request), String(cString: method), String(cString: params)) } }
@_cdecl("TAEngineDevToolsSession") func fakeDevtoolsSession(_ id: UnsafePointer<CChar>, _ request: Int32, _ session: UnsafePointer<CChar>, _ method: UnsafePointer<CChar>, _ params: UnsafePointer<CChar>) { fakeDevtools(id, request, method, params) }

@_cdecl("TAEngineAuthorizeUpdate") func fakeAuthorizeUpdate(_ path: UnsafePointer<CChar>) -> Int32 { 0 }

@_cdecl("TAEngineSuspend") func fakeSuspend(_ id: UnsafePointer<CChar>) { MainActor.assumeIsolated { TestEngine.closes.append(String(cString: id)) } }
@_cdecl("TAEngineSaveSessionStorageTabs") func fakeSaveStorageTabs(_ profile: UnsafePointer<CChar>, _ tabs: UnsafePointer<CChar>) -> Bool { true }
@_cdecl("TAEnginePlace") func fakePlace(_ tab: UnsafePointer<CChar>, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ visible: Bool) {}
@_cdecl("TAEngineAwaitsFirstEmbeddedShow") func fakeAwaitsFirstShow(_ id: UnsafePointer<CChar>) -> Bool { false }
@_cdecl("TAEnginePointerSurfaceIsHidden") func fakePointerSurfaceIsHidden(_ id: UnsafePointer<CChar>) -> Bool { false }
@_cdecl("TAEngineCopyContentDefaults") func fakeCopyContentDefaults(_ profile: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? { nil }
@_cdecl("TAEngineSetContentDefault") func fakeSetContentDefault(_ profile: UnsafePointer<CChar>, _ key: UnsafePointer<CChar>, _ value: UnsafePointer<CChar>) -> Bool { false }
@_cdecl("TAEngineCopySitePermissions") func fakeCopySitePermissions(_ tab: UnsafePointer<CChar>, _ generation: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? { nil }
@_cdecl("TAEngineSetSitePermission") func fakeSetSitePermission(_ tab: UnsafePointer<CChar>, _ generation: UnsafePointer<CChar>, _ origin: UnsafePointer<CChar>, _ key: UnsafePointer<CChar>, _ value: UnsafePointer<CChar>) -> Bool { false }
