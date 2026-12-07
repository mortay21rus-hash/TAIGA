import AppKit
import CoreImage
import ImageIO

@MainActor final class TabsTintView: NSView {
 override func viewDidChangeEffectiveAppearance() {
  super.viewDidChangeEffectiveAppearance(); updateColor()
 }
 func updateColor() {
  let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
  let color = (dark ? NSColor.black : NSColor.white).withAlphaComponent(opaque ? 1 : dark ? 0.62 : 0.52).cgColor
  guard layer?.backgroundColor != color else { return }
  CATransaction.begin(); CATransaction.setDisableActions(true)
  layer?.backgroundColor = color; CATransaction.commit()
 }
}

private enum BackdropRenderer {
 static let context = CIContext(options: [.cacheIntermediates: false])
 static func image(_ data: Data) -> CGImage? {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
         kCGImageSourceCreateThumbnailFromImageAlways: true,
         kCGImageSourceThumbnailMaxPixelSize: 1024,
         kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { return nil }
  let input = CIImage(cgImage: thumbnail)
  let area = input.extent
  let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 18).cropped(to: area)
  let saturated = blurred.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35])
  let mirrored = saturated.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: area.minY + area.maxY))
  return context.createCGImage(mirrored, from: area)
 }
}

/// One memory-only page image shared by all native browser chrome.
/// Refreshes on interaction/navigation rather than a screen-recording timer.
@MainActor final class PageBackdrop {
 let view = NSView()
 private let imageView = NSView()
 private let fallback = NSVisualEffectView()
 private let tint = TabsTintView()
 private let chromeMask = CAShapeLayer()
 private let imageLayer = CALayer()
 private let previousLayer = CALayer()
 private weak var model: BrowserModel?
 private weak var window: NSWindow?
 private struct Source: Equatable {
  let profile: String
  let instance: BrowserInstance
  let url: String
 }
 private var source: Source?
 private var revision = UUID()
 private var pending: DispatchWorkItem?
 private var capture: Task<Void, Never>?
 private var dirty = false
 private var lastCapture = 0.0
 private let captureInterval = 0.5
 private let transitionDuration = 0.45
 private var canvasSize = NSSize.zero
 private var pageRect = NSRect.zero
 private var monitor: Any?
 private var captures = 0
 private var attempts = 0
 private var surfaceCopies = 0
 private var unchangedCaptures = 0
 private var presentedJPEG: String?
 private var imageSize = NSSize.zero

 init(model: BrowserModel, window: NSWindow) {
  self.model = model; self.window = window
  view.wantsLayer = true; view.layer?.mask = chromeMask
  imageView.wantsLayer = true
  for child in [fallback, imageView, tint] as [NSView] { view.addSubview(child) }
  for layer in [previousLayer, imageLayer] {
   layer.contentsGravity = .resize; imageView.layer?.addSublayer(layer)
  }
  fallback.material = .underWindowBackground; fallback.blendingMode = .withinWindow
  fallback.state = .followsWindowActiveState
  tint.wantsLayer = true
  monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseUp, .keyUp, .magnify]) { [weak self] event in
   guard let self, let window = self.window, let eventWindow = event.window,
         eventWindow === window || eventWindow.parent === window else { return event }
   if PageBackdropCoordinates.contains(event.locationInWindow, from: eventWindow, in: window, page: self.pageRect) { self.refresh() }
   return event
  }
 }
 deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

 func layout(page: NSRect, chrome: [NSRect]) {
  guard let window, let bounds = window.contentView?.bounds else { return }
  view.frame = bounds
  let path = CGMutablePath()
  for rect in chrome where !rect.isEmpty { path.addRect(rect.intersection(bounds)) }
  CATransaction.begin(); CATransaction.setDisableActions(true)
  chromeMask.frame = view.bounds; chromeMask.path = path
  for child in [fallback, imageView, tint] as [NSView] { child.frame = view.bounds }
  for layer in [previousLayer, imageLayer] { layer.frame = imageView.bounds }
  CATransaction.commit()
  let resized = canvasSize != bounds.size || pageRect != page
  canvasSize = bounds.size; pageRect = page
  imageView.layer?.backgroundColor = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.12, alpha: 1).cgColor : NSColor.windowBackgroundColor.cgColor
  updateMaterial(); updateSource()
  if resized { refresh() }
 }
 private func updateSource() {
  let next: Source?
  if let model, let tab = model.current, tab.live, !tab.isNewTab, !model.closing {
   next = .init(profile: model.profile, instance: tab.instance, url: tab.url)
  } else { next = nil }
  imageView.isHidden = model?.current?.isNewTab != false
  fallback.isHidden = next != nil
  guard source != next else { return }
  source = next; clear()
  if next != nil { refresh() }
 }
 private func clear() {
  revision = UUID(); imageSize = .zero; presentedJPEG = nil
  CATransaction.begin(); CATransaction.setDisableActions(true)
  for layer in [previousLayer, imageLayer] { layer.removeAllAnimations(); layer.contents = nil; layer.opacity = 1 }
  CATransaction.commit()
  pending?.cancel(); pending = nil; capture?.cancel(); dirty = false
 }
 func observe(_ event: [String: Any]) {
  updateSource()
  guard event["tab"] as? String == source?.instance.id,
        event["generation"] as? String == source?.instance.generation else { return }
  switch event["event"] as? String {
  case "navigation":
   if event["phase"] as? String == "request" { clear() }; refresh()
  case "loading":
   if event["loading"] as? Bool == true { clear() } else { refresh() }
  case "url", "created", "title", "error", "page_scroll_input": refresh()
  default: break
  }
 }
 func refresh() {
  updateMaterial()
  guard source != nil, let model, !model.isTransitioning, !model.closing,
        let window, window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible) else { return }
  dirty = true
  guard pending == nil, capture == nil else { return }
  let now = ProcessInfo.processInfo.systemUptime
  // Throttle rather than debounce: ongoing wheel/momentum events must not
  // postpone the next frame or reject an otherwise current captured image.
  let delay = max(0.03, captureInterval - (now - lastCapture))
  let item = DispatchWorkItem { [weak self] in self?.pending = nil; self?.startCapture() }
  pending = item; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
 }
 private func current(_ owner: Source, _ stamp: UUID) -> Bool {
  guard let model, let tab = model.current else { return false }
  return !model.closing && !model.isTransitioning && source == owner && revision == stamp &&
   model.profile == owner.profile && tab.instance == owner.instance && tab.url == owner.url && tab.live && !tab.isNewTab
 }
 private func startCapture() {
  guard let model, let owner = source, capture == nil,
        model.current?.loading == false, let window, window.isVisible,
        !window.isMiniaturized, window.occlusionState.contains(.visible) else { return }
  let stamp = revision
  dirty = false; lastCapture = ProcessInfo.processInfo.systemUptime; attempts += 1
  capture = Task { [weak self] in
   guard let self else { return }
   defer { self.capture = nil; if self.dirty { self.refresh() } }
   do {
    let tab = owner.instance.id
    var encoded: String?
    if model.engine.features.smallBackdropCapture {
     let copy = try? await model.devtools(tab, "TAIGA.captureBackdrop", timeout: 3)
     encoded = copy?["data"] as? String
    }
    guard current(owner, stamp), !Task.isCancelled else { return }
    let usedSurfaceCopy = encoded?.isEmpty == false
    if !usedSurfaceCopy {
     // A CDP clip temporarily changes the live viewport. On an older engine
     // or when a surface is unavailable, only resize the resulting bitmap.
     let shot = try await model.devtools(tab, "Page.captureScreenshot", [
      "format": "jpeg", "quality": 30, "fromSurface": true, "captureBeyondViewport": false
     ], timeout: 3)
     encoded = shot["data"] as? String
    }
    guard current(owner, stamp), !Task.isCancelled,
     let encoded, !encoded.isEmpty, encoded.utf8.count <= 2_000_000 else { return }
    if encoded == presentedJPEG { unchangedCaptures += 1; return }
    guard let data = Data(base64Encoded: encoded) else { return }
    let rendered = await Task.detached(priority: .utility) { BackdropRenderer.image(data) }.value
    guard current(owner, stamp), !Task.isCancelled, let rendered else { return }
    presentedJPEG = encoded
    imageSize = NSSize(width: rendered.width, height: rendered.height); captures += 1
    if usedSurfaceCopy { surfaceCopies += 1 }
    present(rendered)
   } catch { /* A missing compositor surface keeps the neutral native material. */ }
  }
 }
 private func present(_ image: CGImage) {
  let animate = imageLayer.contents != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  CATransaction.begin(); CATransaction.setDisableActions(true)
  previousLayer.contents = animate ? imageLayer.contents : nil
  imageLayer.contents = image; imageLayer.opacity = 1
  if animate {
   let frame = captures, stamp = revision
   CATransaction.setCompletionBlock { [weak self] in
    // A removed animation also completes. Only release the image for this transition.
    MainActor.assumeIsolated {
     guard let self, self.revision == stamp, self.captures == frame else { return }
     CATransaction.begin(); CATransaction.setDisableActions(true)
     self.previousLayer.contents = nil
     CATransaction.commit()
    }
   }
   let fade = CABasicAnimation(keyPath: "opacity")
   fade.fromValue = 0; fade.toValue = 1; fade.duration = transitionDuration
   fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
   imageLayer.add(fade, forKey: "pageColorTransition")
  } else {
   imageLayer.removeAnimation(forKey: "pageColorTransition")
  }
  CATransaction.commit()
 }
 private func updateMaterial() {
  // A single contrast tint covers the common image; no panel samples desktop glass.
  tint.updateColor()
 }
 var diagnostics: [String: Any] {
  ["source": source == nil ? "wallpaper" : "currentPage", "hasPageImage": imageLayer.contents != nil,
   "hasTransitionImage": previousLayer.contents != nil, "unchangedCaptures": unchangedCaptures,
   "captures": captures, "attempts": attempts, "surfaceCopies": surfaceCopies, "captureInFlight": capture != nil,
   "capturePending": pending != nil,
   "imageWidth": imageSize.width, "imageHeight": imageSize.height,
   "persistentImages": false, "continuousRecording": false,
   "saturation": 1.35, "nativeMaterialOpacity": 0,
   "tabsBackground": "gaussianBlur", "tabsNativeGlass": false, "controlsMaterialHeight": 0, "unifiedChrome": true,
   "tabsTintAlpha": tint.layer?.backgroundColor?.alpha ?? 0,
   "captureChangesViewport": false, "settleDelay": 0,
   "verticallyMirrored": true, "interpolation": "crossfade",
   "maximumCaptureFPS": 1 / captureInterval, "transitionDuration": transitionDuration]
 }
}
