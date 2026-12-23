import AppKit

// Cover only the test window's display, without taking focus or intercepting input.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let args = CommandLine.arguments
guard args.count == 3, let x = Double(args[1]), let y = Double(args[2]),
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: x, y: y)) }) else { exit(1) }
let cover = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
cover.isOpaque = true
cover.backgroundColor = .windowBackgroundColor
cover.ignoresMouseEvents = true
cover.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
cover.level = .floating
let label = NSTextField(labelWithString: "TAIGA Development - проверка видимости окна")
label.sizeToFit()
label.setFrameOrigin(NSPoint(x: (cover.frame.width - label.frame.width) / 2, y: cover.frame.height / 2))
cover.contentView?.addSubview(label)
cover.orderFrontRegardless()

// The driver closes stdin once it observes occlusion. Bound the lifetime even if it stalls.
DispatchQueue.global().async {
    _ = readLine()
    DispatchQueue.main.async { NSApp.terminate(nil) }
}
RunLoop.main.run(until: Date(timeIntervalSinceNow: 5))
