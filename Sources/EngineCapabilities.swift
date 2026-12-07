import Foundation

struct EngineFeatures: Codable, Equatable, Sendable {
 var initiallyHiddenEmbeddedPages = false
 var nativeExtensionWindows = false
 var browserProtocolControl = false
 var persistentExtensions = false
 var historyImport = false
 var verifiedPackageInstalls = false
 var nativeTabActivation = false
 var nativeExtensionNetwork = false
 var smallBackdropCapture = false
 var resumableShutdown = false
 var portableNavigation = false
 var retainedTabDiscard = false
 var singleEntryRetainedDiscard = false
 var allFrameMemoryInspection = false
 var lifecycleHandlerFreeze = false
 var dynamicFrameFreeze = false
 var sessionStorageRestore = false
 var siteZoomImport = false
 var embeddedPageFullscreen = false
 var fdmPublicTransfer = false
 init(nativeExtensionWindows: Bool = false, browserProtocolControl: Bool = false, persistentExtensions: Bool = false, historyImport: Bool = false, verifiedPackageInstalls: Bool = false, nativeTabActivation: Bool = false, nativeExtensionNetwork: Bool = false, smallBackdropCapture: Bool = false) {
  self.nativeExtensionWindows = nativeExtensionWindows; self.browserProtocolControl = browserProtocolControl; self.persistentExtensions = persistentExtensions; self.historyImport = historyImport; self.verifiedPackageInstalls = verifiedPackageInstalls
  self.nativeTabActivation = nativeTabActivation
  self.nativeExtensionNetwork = nativeExtensionNetwork
  self.smallBackdropCapture = smallBackdropCapture
 }
 private enum CodingKeys: CodingKey { case initiallyHiddenEmbeddedPages, nativeExtensionWindows, browserProtocolControl, persistentExtensions, historyImport, verifiedPackageInstalls, nativeTabActivation, nativeExtensionNetwork, smallBackdropCapture, resumableShutdown, portableNavigation, retainedTabDiscard, singleEntryRetainedDiscard, allFrameMemoryInspection, lifecycleHandlerFreeze, dynamicFrameFreeze, sessionStorageRestore, siteZoomImport, embeddedPageFullscreen, fdmPublicTransfer }
 init(from decoder: Decoder) throws {
  let values = try decoder.container(keyedBy: CodingKeys.self)
  initiallyHiddenEmbeddedPages = try values.decodeIfPresent(Bool.self, forKey: .initiallyHiddenEmbeddedPages) ?? false
  nativeExtensionWindows = try values.decodeIfPresent(Bool.self, forKey: .nativeExtensionWindows) ?? false
  browserProtocolControl = try values.decodeIfPresent(Bool.self, forKey: .browserProtocolControl) ?? false
  persistentExtensions = try values.decodeIfPresent(Bool.self, forKey: .persistentExtensions) ?? false
  historyImport = try values.decodeIfPresent(Bool.self, forKey: .historyImport) ?? false
  verifiedPackageInstalls = try values.decodeIfPresent(Bool.self, forKey: .verifiedPackageInstalls) ?? false
  nativeTabActivation = try values.decodeIfPresent(Bool.self, forKey: .nativeTabActivation) ?? false
  nativeExtensionNetwork = try values.decodeIfPresent(Bool.self, forKey: .nativeExtensionNetwork) ?? false
  smallBackdropCapture = try values.decodeIfPresent(Bool.self, forKey: .smallBackdropCapture) ?? false
  resumableShutdown = try values.decodeIfPresent(Bool.self, forKey: .resumableShutdown) ?? false
  portableNavigation = try values.decodeIfPresent(Bool.self, forKey: .portableNavigation) ?? false
  retainedTabDiscard = try values.decodeIfPresent(Bool.self, forKey: .retainedTabDiscard) ?? false
  singleEntryRetainedDiscard = try values.decodeIfPresent(Bool.self, forKey: .singleEntryRetainedDiscard) ?? false
  allFrameMemoryInspection = try values.decodeIfPresent(Bool.self, forKey: .allFrameMemoryInspection) ?? false
  lifecycleHandlerFreeze = try values.decodeIfPresent(Bool.self, forKey: .lifecycleHandlerFreeze) ?? false
  dynamicFrameFreeze = try values.decodeIfPresent(Bool.self, forKey: .dynamicFrameFreeze) ?? false
  sessionStorageRestore = try values.decodeIfPresent(Bool.self, forKey: .sessionStorageRestore) ?? false
  siteZoomImport = try values.decodeIfPresent(Bool.self, forKey: .siteZoomImport) ?? false
  embeddedPageFullscreen = try values.decodeIfPresent(Bool.self, forKey: .embeddedPageFullscreen) ?? false
  fdmPublicTransfer = try values.decodeIfPresent(Bool.self, forKey: .fdmPublicTransfer) ?? false
 }
}
struct EngineCapabilities: Decodable, Equatable, Sendable {
 var features = EngineFeatures()
 var verified = false
 var proprietaryCodecs = false
 var chromiumVersion = "156.0.8078.80"
 init(features: EngineFeatures = .init(), verified: Bool = false, proprietaryCodecs: Bool = false) { self.features = features; self.verified = verified; self.proprietaryCodecs = proprietaryCodecs }
 static let current: Self = {
  guard let file = Bundle.main.url(forResource: "engine", withExtension: "json"), let data = try? Data(contentsOf: file), let capabilities = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
  return capabilities
 }()
 var usesPersistentExtensions: Bool { features.browserProtocolControl && features.persistentExtensions }
}
