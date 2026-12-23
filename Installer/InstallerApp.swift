import AppKit
import SwiftUI

@main @MainActor final class InstallerApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let setup = Setup()
    private var window: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = InstallerApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: localized("Завершить установщик", "Quit Installer"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        NSApp.mainMenu = menu

        let content = NSHostingController(rootView: InstallerView(setup: setup))
        content.sizingOptions = [.preferredContentSize, .minSize, .maxSize]
        let window = NSWindow(contentViewController: content)
        window.title = localized("Установщик TAIGA", "TAIGA Installer")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        Task { await setup.inspect() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !setup.working }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        setup.working ? .terminateCancel : .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
