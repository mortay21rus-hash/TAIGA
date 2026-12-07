"""Check when the address panel appears and how it responds to clicks."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep

from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


INPUT = r"""
import AppKit
import CoreGraphics
import ApplicationServices

let pid = Int32(CommandLine.arguments[1])!
guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "app.taiga.browser.dev",
      CGPreflightPostEventAccess() else { exit(2) }
guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { exit(4) }
let action = CommandLine.arguments[2]
if action == "edit" {
    func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
    }
    let app = AXUIElementCreateApplication(pid)
    guard let focus = attribute(app, kAXFocusedUIElementAttribute), CFGetTypeID(focus) == AXUIElementGetTypeID() else { exit(6) }
    let element = focus as! AXUIElement
    guard attribute(element, kAXRoleAttribute) as? String == kAXTextFieldRole else { exit(6) }
    let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, CommandLine.arguments[3] as CFString)
    guard result == .success else { print("Address field AX result \(result.rawValue)"); exit(7) }
} else if action == "click" {
    let number = CGWindowID(CommandLine.arguments[3])!
    guard let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
          let window = windows.first,
          window[kCGWindowOwnerPID as String] as? Int32 == pid,
          let bounds = window[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: bounds) else { exit(3) }
    let y = CommandLine.arguments.count > 4 ? rect.minY + Double(CommandLine.arguments[4])! : rect.maxY - 100
    let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    func belongsToFixture(_ point: CGPoint) -> Bool {
        let front = onScreen.first { row in
            guard let layer = row[kCGWindowLayer as String] as? Int, (0...NSWindow.Level.modalPanel.rawValue).contains(layer),
                  (row[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let window = CGRect(dictionaryRepresentation: bounds) else { return false }
            return window.contains(point)
        }
        return front?[kCGWindowOwnerPID as String] as? Int32 == pid
    }
    let points = [0.44, 0.37, 0.3, 0.52, 0.23, 0.62].map { CGPoint(x: rect.minX + rect.width * $0, y: y) }
    guard let point = points.first(where: belongsToFixture) else {
        print("A separate application covers the Development click area")
        exit(5)
    }
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
    }
}
"""


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        html = b'''<title>Address picker fixture 1</title>
<body style="height:100vh;margin:0" onclick="this.dataset.clicked=1">Fixture</body>'''
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(html)))
        self.end_headers()
        self.wfile.write(html)


def exercise(app, probe, url):
    with native_test_profile(app.path, foreground=True) as (command, _):
        pid, = executable_owners(app)

        def geometry():
            return command('geometry', {'diagnostics': True})

        def send(action, *args):
            if action == 'click' or not geometry()['appActive']:
                command('window', {'focus': True})
            subprocess.run([str(probe), str(pid), action, *map(str, args)], check=True, timeout=4)
            sleep(.08)

        def popup():
            return next((row for row in geometry()['nativeWindows']
                         if row['visible'] and row['class'].endswith('AddressSuggestionsPanel')), None)

        def hidden_after_history():
            sleep(.4)
            return not popup()

        def selected():
            return next(row['id'] for row in command('tabs', {}) if row['active'])

        def click_browser(offset=None):
            state = geometry()
            number = next(row['number'] for row in state['nativeWindows'] if row['main'])
            if offset is None:
                send('click', number)
            else:
                send('click', number, offset)

        def type_matching_query():
            for _ in range(3):
                click_browser(geometry()['chromeHeight'] - 22)
                send('edit', '1')
                deadline = monotonic() + 1
                while monotonic() < deadline:
                    if popup():
                        return
                    sleep(.05)
            raise AssertionError('Typing the matching fixture query did not show suggestions')

        def open_new_tab():
            command('window', {'focus': True})
            opened = command('open', {})['id']
            if not geometry()['key']:
                command('window', {'focus': True})
            return opened

        command('window', {'x': 16, 'y': 46, 'width': 1100, 'height': 740, 'focus': True})
        tab = command('open', {'url': url})['id']
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression': 'document.title'}) == 'Address picker fixture 1')
        open_new_tab()
        checks = {'newTabShowsNoPopup': hidden_after_history()}
        type_matching_query()
        send('edit', '')
        checks['clearingQueryDismisses'] = hidden_after_history()

        command('activate', {'tab': tab})
        click_browser(geometry()['chromeHeight'] - 22)
        checks['focusOnExistingPageShowsNoPopup'] = hidden_after_history()
        type_matching_query()
        click_browser()
        checks['outsideClickDismisses'] = hidden_after_history()
        checks['outsideClickReachesPage'] = command('evaluate', {
            'tab': tab, 'expression': 'document.body.dataset.clicked === "1"',
        })

        open_new_tab()
        type_matching_query()
        send('edit', ' ')
        checks['whitespaceDismisses'] = hidden_after_history()
        type_matching_query()
        send('click', popup()['number'], 20)
        checks['clickingSuggestionSwitchesToOpenTab'] = hidden_after_history() and selected() == tab
        return {'build': command('status', {})['build'], **checks}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-address-input-') as directory:
        source = Path(directory) / 'Input.swift'
        source.write_text(INPUT)
        probe = source.with_suffix('')
        subprocess.run(['xcrun', 'swiftc', str(source), '-o', str(probe)], check=True)
        with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                result = exercise(inspect_app(args.app), probe, f'http://127.0.0.1:{server.server_port}/picker')
            finally:
                server.shutdown()
    print(json.dumps(result), flush=True)
    assert all(result.values()), result
