import AppKit

@MainActor private weak var trackedView: NSView?

// Compiled only for a dedicated Development test run. Keep the system pointer
// and all events for other applications completely out of this check.
@MainActor
func exerciseStartPage(_ fields: [String: Any], in browser: NSWindow?) throws -> Bool {
 let environment = ProcessInfo.processInfo.environment
 guard Bundle.main.bundleIdentifier == "app.taiga.browser.dev",
       environment["TAIGA_DEFAULTS_SUITE"]?.hasPrefix("app.taiga.qa.") == true,
       environment["TAIGA_DATA_DIR"]?.hasPrefix("/") == true,
       let browser, let screen = browser.screen,
       let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
       CGDisplayIsBuiltin(display.uint32Value) != 0, screen.frame.contains(browser.frame),
       let x = fields["x"] as? Double, let y = fields["y"] as? Double,
       let click = fields["click"] as? Bool else { throw BrowserFailure(message: "Invalid test window") }
 let submit = fields["submit"] as? Bool == true
 if submit || fields["escape"] as? Bool == true {
  let key = submit ? "\r" : "\u{1B}"
  guard let window = NSApp.keyWindow, screen.frame.contains(window.frame), window.isVisible,
        !submit || (window === browser && window.firstResponder is NSTextView),
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
         context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: submit ? 36 : 53)
  else { throw BrowserFailure(message: "Invalid test keyboard target") }
  NSApp.postEvent(event, atStart: false)
  return true
 }
 let point = NSPoint(x: browser.frame.minX + x, y: browser.frame.maxY - y)
 // orderedWindows omits non-activating panels such as address suggestions.
 let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
 guard browser.frame.contains(point), let target = NSApp.window(withWindowNumber: number),
       target.isVisible, !target.ignoresMouseEvents, target.frame.contains(point),
       screen.frame.contains(target.frame) else { throw BrowserFailure(message: "Invalid test point") }
 let types: [NSEvent.EventType] = click ? [.mouseMoved, .leftMouseDown, .leftMouseUp] : [.mouseMoved]
 for type in types {
  guard let event = NSEvent.mouseEvent(with: type, location: target.convertPoint(fromScreen: point),
      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
      context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1,
      pressure: type == .leftMouseDown ? 1 : 0) else { throw BrowserFailure(message: "Unable to create test input") }
  if type == .mouseMoved {
   // Local events do not pass through the window server. Dispatch the same
   // enter/exit pair for registered, visible tab tracking areas at this point.
   func region(_ view: NSView) -> NSView? {
    guard !view.isHidden else { return nil }
    let local = view.convert(event.locationInWindow, from: nil)
    guard view.visibleRect.contains(local) else { return nil }
    if view is TabHoverRegion.Region && view.trackingAreas.contains(where: {
     $0.options.contains([.mouseEnteredAndExited, .inVisibleRect]) && $0.owner === view
    }) { return view }
    for child in view.subviews {
     if let match = region(child) { return match }
    }
    return nil
   }
   let next = target.contentView.flatMap(region)
   if trackedView !== next {
    for (view, kind) in [(trackedView, NSEvent.EventType.mouseExited), (next, .mouseEntered)] {
     guard let view, let message = NSEvent.enterExitEvent(with: kind, location: event.locationInWindow,
       modifierFlags: [], timestamp: event.timestamp, windowNumber: target.windowNumber,
       context: nil, eventNumber: 1, trackingNumber: 0, userData: nil) else { continue }
     if kind == .mouseEntered { view.mouseEntered(with: message) } else { view.mouseExited(with: message) }
    }
    trackedView = next
   }
  }
  NSApp.postEvent(event, atStart: false)
 }
 return true
}
