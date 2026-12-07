import AppKit
@MainActor final class MiniPanelDividerView: NSView {
 weak var model: BrowserModel?
 var left = true
 private var drag: (profile: String, id: String, x: CGFloat, width: Double, left: Bool)?
 override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
 override var mouseDownCanMoveWindow: Bool { false }
 override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
 override func draw(_ dirtyRect: NSRect) {
  NSColor.separatorColor.setFill()
  NSBezierPath(roundedRect: NSRect(x: max(0, bounds.midX - 1.5), y: bounds.midY - 20, width: 3, height: 40), xRadius: 1.5, yRadius: 1.5).fill()
 }
 override func mouseDown(with event: NSEvent) {
  guard let model, !model.isTransitioning, let id = left ? model.leftMiniAppID : model.rightMiniAppID else { return }
  let width = left ? model.coordinator?.visibleLeftPanelWidth : model.coordinator?.visibleRightPanelWidth
  drag = (model.profile, id, event.locationInWindow.x, Double(width ?? 400), left)
 }
 private func update(_ event: NSEvent, commit: Bool) {
  guard let model, let drag, model.profile == drag.profile, !model.isTransitioning,
        (drag.left ? model.leftMiniAppID : model.rightMiniAppID) == drag.id else { return }
  let delta = Double(event.locationInWindow.x - drag.x) * (drag.left ? 1 : -1)
  do { try model.resizeMiniApp(drag.id, width: drag.width + delta, commit: commit) } catch { model.status = error.localizedDescription }
 }
 override func mouseDragged(with event: NSEvent) { update(event, commit: false) }
 override func mouseUp(with event: NSEvent) { update(event, commit: true); drag = nil }
}
