import AppKit

@main struct PageBackdropCoordinatesTests {
 @MainActor static func main() {
  _ = NSApplication.shared.setActivationPolicy(.prohibited)
  func check(_ value: Bool, _ name: String) {
   guard value else { fatalError(name) }; print("PASS \(name)")
  }
  // These windows stay hidden; the test neither focuses an app nor posts input.
  let window = NSWindow(contentRect: NSRect(x: 80, y: 150, width: 900, height: 650), styleMask: .borderless, backing: .buffered, defer: true)
  let page = NSRect(x: 48, y: 0, width: 852, height: 538)
  let child = NSWindow(contentRect: window.convertToScreen(page), styleMask: .borderless, backing: .buffered, defer: true)
  let childPoint = NSPoint(x: 740, y: 100)
  let oldScreenPage = window.convertToScreen(page)
  check(PageBackdropCoordinates.contains(NSPoint(x: 788, y: 100), from: window, in: window, page: page), "parent input is inside the original page")
  check(PageBackdropCoordinates.contains(childPoint, from: child, in: window, page: page), "embedded surface input maps into the original page")

  window.setFrameOrigin(NSPoint(x: 650, y: 230))
  child.setFrame(window.convertToScreen(page), display: false)
  check(!oldScreenPage.contains(child.convertPoint(toScreen: childPoint)), "moved-window fixture lies outside the stale screen rectangle")
  check(PageBackdropCoordinates.contains(NSPoint(x: 788, y: 100), from: window, in: window, page: page), "parent page input survives a window move without layout")
  check(PageBackdropCoordinates.contains(childPoint, from: child, in: window, page: page), "embedded page input survives a window move without layout")
  check(!PageBackdropCoordinates.contains(NSPoint(x: 500, y: 600), from: window, in: window, page: page), "toolbar input does not refresh the page backdrop")
  check(!PageBackdropCoordinates.contains(NSPoint(x: 20, y: 100), from: window, in: window, page: page), "mini-app rail input does not refresh the page backdrop")
  check(!window.isVisible && !child.isVisible && !NSApp.isActive, "coordinate tests never show or activate their windows")
 }
}
