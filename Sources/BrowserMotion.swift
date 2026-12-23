import AppKit
import SwiftUI

@MainActor enum BrowserMotion {
 static let spring = Spring(stiffness: 270, damping: 22)
 static let key = "taiga.panel.arrival"
 static let returnKey = "taiga.panel.return"
 static var enabled: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

 // A toolbar action can open a transient popover without taking the key
 // window away from the embedded website. Escape still belongs to the menu.
 static func dismissTopPopover() -> Bool {
  guard let top = PanelArrival.Controller.top, top.view.window?.isVisible == true,
        let dismiss = top.close else { return false }
  dismiss()
  return true
 }

 static func point(_ source: NSView?) -> NSPoint? {
  guard let source, let parent = source.window, parent.isVisible,
        !source.isHiddenOrHasHiddenAncestor, source.visibleRect.intersects(source.bounds) else { return nil }
  let rect = parent.convertToScreen(source.convert(source.bounds.intersection(source.visibleRect), to: nil))
  return NSPoint(x: rect.midX, y: rect.midY)
 }

 // Apply the same transform in screen coordinates for flipped SwiftUI hosts
 // and unflipped layers. A live website keeps its original viewport throughout.
 private static func transform(layer: CALayer, frame: NSRect, toward point: NSPoint, scale: CGFloat) -> CATransform3D {
  let flipped = layer.superlayer?.isGeometryFlipped == true
  let dx = point.x - frame.minX - layer.anchorPoint.x * frame.width
  let dy = (flipped ? frame.maxY - point.y : point.y - frame.minY) - layer.anchorPoint.y * frame.height
  var result = CATransform3DMakeScale(scale, scale, 1)
  result.m41 = dx * (1 - scale)
  result.m42 = dy * (1 - scale)
  return result
 }

 private static func animation(from start: CATransform3D, to end: CATransform3D) -> CASpringAnimation {
  let animation = CASpringAnimation(keyPath: "transform")
  animation.stiffness = spring.stiffness
  animation.damping = spring.damping
  animation.fromValue = start
  animation.toValue = end
  animation.duration = animation.settlingDuration
  return animation
 }

 static func present(_ window: NSWindow, from source: NSView? = nil) {
  guard enabled, let view = window.contentView, !view.bounds.isEmpty else { return }
  if let source {
   for case let panel as PanelReturn in NSApp.windows where panel.source === source { panel.finish() }
  }
  view.wantsLayer = true
  guard let layer = view.layer else { return }
  let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
  let target = point(source) ?? NSPoint(x: frame.midX, y: frame.maxY)
  let origin = NSPoint(x: min(frame.maxX, max(frame.minX, target.x)), y: min(frame.maxY, max(frame.minY, target.y)))
  let shrink = min(0.13, 56 / max(frame.width, frame.height))
  let start = transform(layer: layer, frame: frame, toward: origin, scale: 1 - shrink)
  layer.add(animation(from: start, to: CATransform3DIdentity), forKey: key)
 }

 // The first compression reaches the button in about 190 ms. Fade only on
 // arrival so the overshoot cannot make a second, inverted copy appear.
 static func collapse(_ layer: CALayer, frame: NSRect, toward target: NSPoint,
                      from start: CATransform3D, completion: @escaping @MainActor () -> Void) {
  let end = transform(layer: layer, frame: frame, toward: target, scale: 0.08)
  let spring = animation(from: start, to: end)
  let fade = CAKeyframeAnimation(keyPath: "opacity")
  fade.values = [1, 1, 0.75, 0]
  fade.keyTimes = [0, 0.40, 0.66, 1]
  fade.duration = 0.23
  let group = CAAnimationGroup()
  group.animations = [spring, fade]
  group.duration = fade.duration
  group.fillMode = .forwards
  group.isRemovedOnCompletion = false
  CATransaction.begin()
  CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
  layer.add(group, forKey: returnKey)
  CATransaction.commit()
 }

 // AppKit removes the host as soon as the transient popover closes, even
 // when the user clicks outside it. Carry just its last drawing to the button.
 @discardableResult
 static func dismiss(_ window: NSWindow, to source: NSView?, fallback: NSPoint? = nil) -> Bool {
  guard enabled, window.isVisible, !window.isMiniaturized, !NSApp.isHidden,
        let view = window.contentView, !view.bounds.isEmpty,
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
  let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
  let top = NSPoint(x: frame.midX, y: frame.maxY)
  let destination = point(source) ?? fallback ?? top
  let target = window.screen?.frame.contains(destination) == true ? destination : top
  let start = view.layer?.presentation()?.transform ?? CATransform3DIdentity
  view.effectiveAppearance.performAsCurrentDrawingAppearance {
   view.cacheDisplay(in: view.bounds, to: bitmap)
  }
  guard let image = bitmap.cgImage else { return false }
  let panel = PanelReturn(image: image, frame: frame, target: target, source: source)
  panel.level = window.level
  panel.order(.above, relativeTo: window.windowNumber)
  collapse(panel.drawing, frame: frame, toward: target, from: start) { panel.finish() }
  return true
 }
}

// No input, focus, history or retained image after the short return.
private final class PanelReturn: NSPanel {
 weak var source: NSView?
 let drawing = CALayer()
 override var canBecomeKey: Bool { false }
 override var canBecomeMain: Bool { false }

 init(image: CGImage, frame: NSRect, target: NSPoint, source: NSView?) {
  let canvas = frame.union(NSRect(origin: target, size: NSSize(width: 1, height: 1)))
  self.source = source
  super.init(contentRect: canvas, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  isReleasedWhenClosed = false
  isOpaque = false
  backgroundColor = .clear
  hasShadow = false
  animationBehavior = .none
  ignoresMouseEvents = true
  isExcludedFromWindowsMenu = true
  collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
  setAccessibilityElement(false)
  contentView?.wantsLayer = true
  drawing.frame = frame.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
  drawing.contents = image
  drawing.masksToBounds = true
  drawing.cornerCurve = .continuous
  drawing.cornerRadius = min(22, frame.height * 0.22)
  contentView?.layer?.addSublayer(drawing)
 }
 func finish() {
  orderOut(nil)
  drawing.removeAllAnimations()
  drawing.contents = nil
 }
}

// Named controls are also used by panels that can be invoked via shortcuts.
// Resolve the live view at dismissal so moving a window or scrolling the rail
// does not leave an obsolete screen coordinate behind.
enum MotionTarget: Equatable {
 case site(String), assistant, tools, settings, rail, manager, addSite, theme, addBookmark, colors

 @MainActor var view: NSView? {
  MotionMarker.all.allObjects.first { $0.target == self && BrowserMotion.point($0) != nil }
 }
}

private final class MotionMarker: NSView {
 static let all = NSHashTable<MotionMarker>.weakObjects()
 var target: MotionTarget?
 override func hitTest(_ point: NSPoint) -> NSView? { nil }
 override func viewDidMoveToWindow() {
  super.viewDidMoveToWindow()
  if window != nil { Self.all.add(self) } else { Self.all.remove(self) }
 }
}

private struct MotionSource: NSViewRepresentable {
 let target: MotionTarget
 func makeNSView(context: Context) -> MotionMarker { MotionMarker() }
 func updateNSView(_ view: MotionMarker, context: Context) { view.target = target }
}

extension NSWindow {
 private var panelControl: MotionTarget { identifier?.rawValue == "taiga.settings" ? .settings : .tools }
 func showBrowserPanel() {
  let opening = !isVisible
  makeKeyAndOrderFront(nil)
  if opening {
   BrowserMotion.present(self, from: panelControl.view)
   NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: self)
   NotificationCenter.default.addObserver(self, selector: #selector(browserPanelWillClose(_:)), name: NSWindow.willCloseNotification, object: self)
  }
 }
 @objc private func browserPanelWillClose(_ notification: Notification) {
  BrowserMotion.dismiss(self, to: panelControl.view)
 }
 func hideBrowserPanel() {
  BrowserMotion.dismiss(self, to: panelControl.view)
  orderOut(nil)
 }
 var returnLayer: CALayer? {
  if let panel = self as? PanelReturn { return panel.drawing }
  return contentView?.layer
 }
}

private struct PanelArrival: NSViewControllerRepresentable {
 weak var source: NSView?
 var target: MotionTarget?
 var close: (() -> Void)?
 final class Controller: NSViewController {
  static weak var top: Controller?
  private weak var previous: Controller?
  var close: (() -> Void)?
  weak var source: NSView?
  var target: MotionTarget?
  private var click: NSPoint?
  override func loadView() { view = NSView() }

  override func viewWillAppear() {
   super.viewWillAppear()
   guard let window = view.window else { return }
   if close != nil, Self.top !== self {
    previous = Self.top
    Self.top = self
   }
   window.alphaValue = 1
   NotificationCenter.default.addObserver(self, selector: #selector(willClose(_:)), name: NSPopover.willCloseNotification, object: nil)
   if source == nil, let event = NSApp.currentEvent, event.type == .leftMouseUp,
      let parent = event.window, parent !== window, ProcessInfo.processInfo.systemUptime - event.timestamp < 0.35 {
    click = parent.convertPoint(toScreen: event.locationInWindow)
   }
   DispatchQueue.main.async { [weak self, weak window] in
    guard let self, let window, self.view.window === window, self.source?.window !== window else { return }
    BrowserMotion.present(window, from: self.source ?? self.target?.view)
   }
  }

  @objc private func willClose(_ notification: Notification) {
   guard let popover = notification.object as? NSPopover, let window = view.window,
         popover.contentViewController?.view.window === window else { return }
   if BrowserMotion.dismiss(window, to: source) { popover.animates = false }
  }

  override func viewWillDisappear() {
   if Self.top === self { Self.top = previous }
   NotificationCenter.default.removeObserver(self, name: NSPopover.willCloseNotification, object: nil)
   if let window = view.window, window.sheetParent != nil,
      BrowserMotion.dismiss(window, to: target?.view, fallback: click) {
    window.alphaValue = 0
   }
   super.viewWillDisappear()
  }
 }
 func makeNSViewController(context: Context) -> Controller { Controller() }
 func updateNSViewController(_ controller: Controller, context: Context) {
  controller.source = source
  controller.target = target
  controller.close = close
 }
}

private struct PanelSource: NSViewRepresentable {
 let anchor: NSView
 func makeNSView(context: Context) -> NSView { anchor }
 func updateNSView(_ view: NSView, context: Context) {}
}

private struct BrowserPopover<Popup: View>: ViewModifier {
 @Binding var isPresented: Bool
 let arrowEdge: Edge?
 let popup: () -> Popup
 @State private var anchor = NSView()

 func body(content: Content) -> some View {
  content
   .background { PanelSource(anchor: anchor).allowsHitTesting(false).accessibilityHidden(true) }
   .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
    popup().background { PanelArrival(source: anchor, close: { isPresented = false }).allowsHitTesting(false) }
   }
 }
}

extension View {
 func motionTarget(_ target: MotionTarget) -> some View {
  background { MotionSource(target: target).allowsHitTesting(false).accessibilityHidden(true) }
 }

 func springPopover<Popup: View>(isPresented: Binding<Bool>, arrowEdge: Edge? = nil,
                                 @ViewBuilder content: @escaping () -> Popup) -> some View {
  modifier(BrowserPopover(isPresented: isPresented, arrowEdge: arrowEdge, popup: content))
 }

 func springSheet<Sheet: View>(isPresented: Binding<Bool>, from target: MotionTarget? = nil,
                               @ViewBuilder content: @escaping () -> Sheet) -> some View {
  sheet(isPresented: isPresented) { content().background { PanelArrival(target: target).allowsHitTesting(false) } }
 }

 func springSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>, from target: MotionTarget? = nil,
                                                  @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
  sheet(item: item) { item in content(item).background { PanelArrival(target: target).allowsHitTesting(false) } }
 }
}
