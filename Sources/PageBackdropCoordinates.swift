import AppKit

@MainActor enum PageBackdropCoordinates {
 static func contains(_ point: NSPoint, from eventWindow: NSWindow, in window: NSWindow, page: NSRect) -> Bool {
  let screenPoint = eventWindow.convertPoint(toScreen: point)
  return page.contains(window.convertPoint(fromScreen: screenPoint))
 }
}
