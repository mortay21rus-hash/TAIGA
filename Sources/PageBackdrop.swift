import AppKit
import CoreImage
import ImageIO

private enum BackdropRenderer {
 static let context = CIContext(options: [.cacheIntermediates: false])
 static func image(_ data: Data) -> CGImage? {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
         kCGImageSourceCreateThumbnailFromImageAlways: true,
         kCGImageSourceThumbnailMaxPixelSize: 512,
         kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { return nil }
  let input = CIImage(cgImage: thumbnail)
  let area = input.extent
  // Keep the whole window in the same palette even on pages with a contrasting sidebar.
  let average = input.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: area)])
  // Materialize the single pixel. Core Image can otherwise return transparent
  // black for the reduction when it also processes the mirrored output.
  guard let mean = context.createCGImage(average, from: average.extent) else { return nil }
  let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 22).cropped(to: area)
  let unified = blurred.applyingFilter("CIDissolveTransition", parameters: [
   kCIInputTargetImageKey: CIImage(cgImage: mean).clampedToExtent(), kCIInputTimeKey: 0.60
  ]).cropped(to: area)
  let mirrored = unified.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: area.minY + area.maxY))
  return context.createCGImage(mirrored, from: area)
 }
}

/// One memory-only page image shared by all native browser chrome.
/// Refreshes on interaction/navigation rather than a screen-recording timer.
@MainActor final class PageBackdrop {
 let view = NSView()
 private let imageView = NSView()
 private let fallback = NSVisualEffectView()
 private let tint = NSView()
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
  view.isHidden = true; view.wantsLayer = true; view.layer?.mask = chromeMask
  chromeMask.fillRule = .evenOdd
  imageView.wantsLayer = true
  for child in [fallback, imageView, tint] as [NSView] { view.addSubview(child) }
  for layer in [previousLayer, imageLayer] {
   layer.contentsGravity = .resize; imageView.layer?.addSublayer(layer)
  }
  fallback.material = .underWindowBackground; fallback.blendingMode = .withinWindow
  fallback.state = .followsWindowActiveState
  tint.wantsLayer = true
  monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseUp, .keyUp, .magnify]) { [weak self] event in
   guard let self, !self.view.isHidden, let window = self.window, let eventWindow = event.window,
         eventWindow === window || eventWindow.parent === window else { return event }
   if PageBackdropCoordinates.contains(event.locationInWindow, from: eventWindow, in: window, page: self.pageRect) { self.refresh() }
   return event
  }
 }
 deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

 func layout(page: NSRect, enabled: Bool) {
  guard enabled else {
   if !view.isHidden {
    view.isHidden = true
    source = nil
    clear()
   }
   return
  }
  guard let window, let bounds = window.contentView?.bounds else { return }
  view.isHidden = false
  view.frame = bounds
  // A single continuous layer surrounds the page, including both panel corners.
  let path = CGMutablePath()
  path.addRect(bounds)
  path.addRect(page)
  CATransaction.begin(); CATransaction.setDisableActions(true)
  chromeMask.frame = view.bounds; chromeMask.path = path
  for child in [fallback, imageView, tint] as [NSView] { child.frame = view.bounds }
  for layer in [previousLayer, imageLayer] { layer.frame = imageView.bounds }
  CATransaction.commit()
  let resized = canvasSize != bounds.size || pageRect != page
  canvasSize = bounds.size; pageRect = page
  imageView.layer?.backgroundColor = window.backgroundColor.cgColor
  updateSource()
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
  guard !view.isHidden else { return }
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
  guard !view.isHidden else { return }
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
  return !view.isHidden && !model.closing && !model.isTransitioning && source == owner && revision == stamp &&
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
 func setTint(_ color: NSColor, opacity: Double) {
  // A single tint covers both axes of the shared blur.
  let fill = color.withAlphaComponent(opacity).cgColor
  guard tint.layer?.backgroundColor != fill else { return }
  CATransaction.begin(); CATransaction.setDisableActions(true)
  tint.layer?.backgroundColor = fill
  imageView.layer?.backgroundColor = color.cgColor
  CATransaction.commit()
 }
 var diagnostics: [String: Any] {
  ["source": view.isHidden ? "solid" : source == nil ? "wallpaper" : "currentPage", "hasPageImage": imageLayer.contents != nil,
   "hasTransitionImage": previousLayer.contents != nil, "unchangedCaptures": unchangedCaptures,
   "captures": captures, "attempts": attempts, "surfaceCopies": surfaceCopies, "captureInFlight": capture != nil,
   "capturePending": pending != nil,
   "imageWidth": imageSize.width, "imageHeight": imageSize.height,
   "persistentImages": false, "continuousRecording": false,
   "saturation": 1.0, "nativeMaterialOpacity": 0,
   "tabsBackground": view.isHidden ? "solid" : "gaussianBlur", "tabsNativeGlass": false, "controlsMaterialHeight": 0, "unifiedChrome": true,
   "tabsTintAlpha": view.isHidden ? 0 : tint.layer?.backgroundColor?.alpha ?? 0,
   "captureChangesViewport": false, "settleDelay": 0,
   "verticallyMirrored": true, "interpolation": "crossfade",
   "maximumCaptureFPS": view.isHidden ? 0 : 1 / captureInterval, "transitionDuration": transitionDuration]
 }
}
