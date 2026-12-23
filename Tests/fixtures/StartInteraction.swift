import AppKit
import ApplicationServices

// Interact only with the isolated Development browser on the laptop.
let args = CommandLine.arguments
guard let screen = NSScreen.screens.first(where: {
 let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
 return id.map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false
}) else { exit(2) }
if args[1] == "screen" {
 let rect = screen.visibleFrame
 print("\(rect.minX) \(rect.minY) \(rect.width) \(rect.height)")
 exit(0)
}
if args[1] == "sample-panel", args.count > 5 {
 guard let image = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: args[2])))?.cgImage,
       let width = Double(args[3]), let height = Double(args[4]),
       width > 0, height > 0, (args.count - 5).isMultiple(of: 2),
       let space = CGColorSpace(name: CGColorSpace.sRGB),
       let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
       let bytes = pixel.data?.assumingMemoryBound(to: UInt8.self) else { exit(4) }
 // Convert from the capture's embedded profile instead of assuming device RGB.
 var samples: [[Int]] = []
 for i in stride(from: 5, to: args.count, by: 2) {
  guard let x = Double(args[i]), let y = Double(args[i + 1]),
        (0..<width).contains(x), (0..<height).contains(y) else { exit(4) }
  let col = Int(x * Double(image.width) / width), row = Int(y * Double(image.height) / height)
  pixel.draw(image, in: CGRect(x: -col, y: row + 1 - image.height, width: image.width, height: image.height))
  samples.append([Int(bytes[0]), Int(bytes[1]), Int(bytes[2])])
 }
 print(String(decoding: try JSONSerialization.data(withJSONObject: samples), as: UTF8.self))
 exit(0)
}
if args[1] == "compare-panels", args.count == 4 {
 // Sample the window, including the margins outside the two glass surfaces.
 guard let first = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: args[2]))),
       let second = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: args[3]))),
       first.pixelsWide == second.pixelsWide, first.pixelsHigh == second.pixelsHigh else { exit(4) }
 var difference = 0.0, samples = 0
 for y in stride(from: 50, to: first.pixelsHigh - 12, by: 11) {
  for x in stride(from: 10, to: first.pixelsWide - 10, by: 11) {
   guard let a = first.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
         let b = second.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { exit(4) }
   difference += abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
              + abs(a.blueComponent - b.blueComponent)
   samples += 3
  }
 }
 guard samples > 0 else { exit(4) }
 print(255 * difference / Double(samples))
 exit(0)
}
let pid = pid_t(args[1])!
let number = CGWindowID(args[2])!
guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "app.taiga.browser.dev",
      let window = (CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]])?.first,
      window[kCGWindowOwnerPID as String] as? Int32 == pid,
      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
      let rect = CGRect(dictionaryRepresentation: bounds),
      let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
      CGDisplayBounds(display.uint32Value).contains(rect) else { exit(3) }

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
 var value: CFTypeRef?
 return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}
var actions = [
 "select-light": ("AXButton", "Светлая"),
 "reset": ("AXButton", "Сбросить настройки часов"), "cancel": ("AXButton", "Отмена"),
 "frost": ("AXCheckBox", "Матовость как на всей вкладке"), "auto": ("AXCheckBox", "wallpaper.automatic"),
 "spring": ("AXRadioButton", "Весна"), "winter": ("AXRadioButton", "Зима"),
 "choose-silk": ("AXButton", "wallpaper.silk"), "choose-evening": ("AXButton", "wallpaper.evening"),
 "choose-night": ("AXButton", "wallpaper.night"),
 "clock-controls": ("AXButton", "start.clock"),
 "library.close": ("AXButton", "library.close"), "bookmarks.add": ("AXButton", "bookmarks.add"),
 "overview": ("AXButton", "Вкладки и группы"),
 "extensions": ("AXButton", "Расширения"), "translate": ("AXButton", "Перевод на русский"),
 "media": ("AXButton", "Аудио и видео"),
 "pause": ("AXButton", "Приостановить загрузку taiga-fixture.zip"),
 "resume": ("AXButton", "Продолжить загрузку taiga-fixture.zip"),
 "cancel-download": ("AXButton", "Отменить загрузку taiga-fixture.zip")
]
let action = args[3]
if action == "edit-address", args.count == 5 {
 let app = AXUIElementCreateApplication(pid)
 guard let focus = attribute(app, kAXFocusedUIElementAttribute),
       CFGetTypeID(focus) == AXUIElementGetTypeID() else { exit(6) }
 let field = focus as! AXUIElement
 guard attribute(field, kAXRoleAttribute) as? String == kAXTextFieldRole,
       attribute(field, kAXIdentifierAttribute) as? String != "start.search" else { exit(6) }
 exit(AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, args[4] as CFString) == .success ? 0 : 7)
}
if action.hasPrefix("toolbar.") || action == "downloads.actions" || action.hasPrefix("miniapps.") || action.hasPrefix("library.toolbar.") || action.hasPrefix("library.rail.") ||
   action.hasPrefix("settings.page.") || action.hasPrefix("settings.theme.") ||
   action.hasPrefix("settings.language.") || action.hasPrefix("downloads.filter.") || action == "settings.sidebar" {
 actions[action] = ("AXButton", action)
}
if action == "compact-settings" {
 let app = AXUIElementCreateApplication(pid)
 guard let focused = attribute(app, kAXFocusedWindowAttribute) else { exit(7) }
 let target = focused as! AXUIElement
 let title = "Настройки TAIGA"
 guard attribute(target, kAXTitleAttribute) as? String == title,
       let pos = attribute(target, kAXPositionAttribute) else { exit(7) }
 var point = CGPoint.zero
 var size = CGSize(width: 800, height: 550)
 guard AXValueGetValue(pos as! AXValue, .cgPoint, &point), rect.origin == point,
       rect.contains(CGRect(origin: point, size: size)), let value = AXValueCreate(.cgSize, &size) else { exit(7) }
 exit(AXUIElementSetAttributeValue(target, kAXSizeAttribute as CFString, value) == .success ? 0 : 6)
}
let searches = ["edit-start": "start.search", "filter-history": "history.search", "filter-settings": "settings.search", "filter-downloads": "downloads.search",
                "filter-bookmarks": "bookmarks.search", "filter-tasks": "tasks.search"]
if action == "controls" || searches[action] != nil || actions[action] != nil {
 var controls: [[String: Any]] = []
 func inspect(_ element: AXUIElement) {
  let role = attribute(element, kAXRoleAttribute) as? String ?? ""
  if role == "AXWebArea" { return }
  if let search = searches[action], args.count == 5, role == "AXTextField",
     attribute(element, kAXIdentifierAttribute) as? String == search {
   guard AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { exit(6) }
   var range = CFRange(location: 0, length: (attribute(element, kAXValueAttribute) as? String ?? "").utf16.count)
   guard let selection = AXValueCreate(.cfRange, &range),
         AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, selection) == .success else { exit(6) }
   exit(AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, args[4] as CFString) == .success ? 0 : 6)
  }
  if let (target, label) = actions[args[3]], role == target || (target == "AXCheckBox" && role == "AXSwitch"),
     [kAXDescriptionAttribute, kAXTitleAttribute, kAXIdentifierAttribute].contains(where: {
      attribute(element, $0) as? String == label
     }) {
   exit(AXUIElementPerformAction(element, kAXPressAction as CFString) == .success ? 0 : 6)
  }
  let isHeading = attribute(element, kAXIdentifierAttribute) as? String == "settings.title"
  if isHeading || ["AXTextField", "AXButton", "AXSlider", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXSwitch"].contains(role),
     let pos = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute) {
   var p = CGPoint.zero
   var s = CGSize.zero
   if AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) {
    let identifier = attribute(element, kAXIdentifierAttribute) as? String ?? ""
    var control: [String: Any] = ["role": role, "name": attribute(element, kAXDescriptionAttribute) as? String ?? "",
                     "id": identifier,
                     "title": attribute(element, kAXTitleAttribute) as? String ?? "",
                     "focused": attribute(element, kAXFocusedAttribute) as? Bool ?? false,
                     "x": p.x - rect.minX, "y": p.y - rect.minY, "width": s.width, "height": s.height]
    if identifier == "start.search", let text = attribute(element, kAXValueAttribute) as? String {
     control["empty"] = text.isEmpty
    }
    controls.append(control)
   }
  }
  for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { inspect(child) }
 }
 let app = AXUIElementCreateApplication(pid)
 for item in attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { inspect(item) }
 if action != "controls" { exit(7) }
 let data = try JSONSerialization.data(withJSONObject: controls)
 print(String(decoding: data, as: UTF8.self))
 exit(0)
}
