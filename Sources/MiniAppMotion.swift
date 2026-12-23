import AppKit

// CEF draws each mini-app in a separate borderless child window. Animate its
// live layer, keeping the responsive viewport and the site's input intact.
@MainActor final class MiniAppMotion {
 struct Pane {
  let page: String
  let button: MotionTarget
 }

 @MainActor private final class Exit: NSObject {
  weak var window: NSWindow?
  let color: NSColor
  let opaque: Bool
  let ignored: Bool
  let start: NSPoint
  let edge: NSPoint
  let offset: NSSize
  private var link: CADisplayLink?

  init(_ window: NSWindow, target: NSPoint) {
   // The icon lies just outside the child window. Move the child only the
   // distance beyond its edge, otherwise the final frames would be clipped.
   let rect = window.frame
   start = rect.origin
   edge = NSPoint(x: min(rect.maxX, max(rect.minX, target.x)), y: min(rect.maxY, max(rect.minY, target.y)))
   offset = NSSize(width: target.x - edge.x, height: target.y - edge.y)
   self.window = window
   color = window.backgroundColor
   opaque = window.isOpaque
   ignored = window.ignoresMouseEvents
   super.init()
   window.ignoresMouseEvents = true
   window.isOpaque = false
   window.backgroundColor = .clear
   if offset != .zero {
    link = window.displayLink(target: self, selector: #selector(step))
    link?.add(to: .main, forMode: .common)
   }
  }

  @objc private func step() {
   guard let window, let layer = window.contentView?.layer?.presentation() else { return }
   let progress = 1 - layer.transform.m11
   let point = NSPoint(x: start.x + (offset.width * progress).rounded(),
                       y: start.y + (offset.height * progress).rounded())
   if window.frame.origin != point { window.setFrameOrigin(point) }
  }

  func restore() {
   link?.invalidate()
   link = nil
   guard let window else { return }
   window.contentView?.layer?.removeAnimation(forKey: BrowserMotion.returnKey)
   if window.frame.origin != start { window.setFrameOrigin(start) }
   window.backgroundColor = color
   window.isOpaque = opaque
   window.ignoresMouseEvents = ignored
  }
 }

 private var active: Pane?
 private var appearing = false
 private var exits: [String: Exit] = [:]

 private func surface(_ page: String, in parent: NSWindow) -> NSWindow? {
  let identifier = NSUserInterfaceItemIdentifier("app.taiga.browser.embedded-surface." + page)
  return parent.childWindows?.first { $0.identifier == identifier && $0.isVisible }
 }

 func reset() {
  active = nil
  appearing = false
  for (page, exit) in exits {
   TAEnginePlace(page, 0, 0, 1, 1, false)
   exit.restore()
  }
  exits.removeAll()
 }

 func update(_ next: Pane?, in parent: NSWindow, animate: Bool, hidingRail: Bool) {
  guard animate, BrowserMotion.enabled else {
   reset()
   active = next
   return
  }
  let previous = active
  active = next
  guard previous?.page != next?.page else { return }
  appearing = next != nil
  if let next { exits.removeValue(forKey: next.page)?.restore() }
  guard let old = previous, let window = surface(old.page, in: parent),
        let layer = window.contentView?.layer else { return }
  let button = hidingRail && old.button != .assistant ? MotionTarget.rail : old.button
  let destination = BrowserMotion.point(button.view ?? MotionTarget.rail.view)
   ?? NSPoint(x: window.frame.minX, y: window.frame.maxY)
  let exit = Exit(window, target: destination)
  exits[old.page] = exit
  let start = layer.presentation()?.transform ?? CATransform3DIdentity
  layer.removeAnimation(forKey: BrowserMotion.key)
  BrowserMotion.collapse(layer, frame: window.frame, toward: exit.edge, from: start) { [weak self] in
   // A second click may already have returned this very same CEF window.
   guard let self, self.exits[old.page] === exit else { return }
   self.exits[old.page] = nil
   TAEnginePlace(old.page, 0, 0, 1, 1, false)
   exit.restore()
  }
 }

 func hide(_ page: String) {
  if exits[page] == nil { TAEnginePlace(page, 0, 0, 1, 1, false) }
 }

 func didLayout(in parent: NSWindow) {
  guard appearing, let active, let window = surface(active.page, in: parent) else { return }
  appearing = false
  BrowserMotion.present(window, from: active.button.view ?? MotionTarget.rail.view)
 }
}
