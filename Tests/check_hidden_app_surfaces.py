"""Check native app hiding and restoring a live page in a signed Development app."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import sleep

from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


HTML = b"""<!doctype html><meta charset=utf-8><title>Hidden surface fixture</title>
<style>
body { height: 3600px; }
#animation { position: fixed; top: 50px; width: 20px; height: 20px; background: #008573;
             animation: move 1s linear infinite alternate; }
@keyframes move { to { transform: translateX(240px); } }
</style>
<textarea id="draft"></textarea><div id="animation"></div>
<script>
window.framesRendered = 0;
const tick = () => { window.framesRendered++; requestAnimationFrame(tick); };
requestAnimationFrame(tick);
</script>
"""

WINDOW_PROBE = """import AppKit
import ApplicationServices
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
guard let app = NSRunningApplication(processIdentifier: pid) else { exit(2) }
if CommandLine.arguments.contains("hide") {
    func value<T>(_ key: String, from element: AXUIElement) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result as? T
    }
    func children(of element: AXUIElement) -> [AXUIElement] { value("AXChildren", from: element) ?? [] }
    func press(_ element: AXUIElement) -> Bool { AXUIElementPerformAction(element, "AXPress" as CFString) == .success }
    let target = AXUIElementCreateApplication(pid)
    guard AXIsProcessTrusted(), app.isActive, let bar: AXUIElement = value("AXMenuBar", from: target),
          let main = children(of: bar).first(where: {
              let name: String = value("AXTitle", from: $0) ?? ""
              return name.hasPrefix("TAIGA")
          }), press(main), let items = children(of: main).first,
          let hide = children(of: items).first(where: { (value("AXTitle", from: $0) as String?) == "Скрыть TAIGA" }),
          press(hide) else { exit(3) }
    exit(0)
}
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let visible = windows.filter {
    ($0[kCGWindowOwnerPID as String] as? Int32) == pid &&
    ($0[kCGWindowLayer as String] as? Int) == 0
}.count
print(app.isHidden ? 1 : 0, visible)
"""


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(HTML)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(HTML)


def exercise(app, origin, probe):
    with native_test_profile(app.path, foreground=True) as (command, _):
        pid, = executable_owners(app)
        tab = command("open", {"url": origin})["id"]

        def evaluate(expression):
            result = command("cdp", {"tab": tab, "method": "Runtime.evaluate",
                                     "params": {"expression": expression, "returnByValue": True}})
            assert "exceptionDetails" not in result
            return result["result"].get("value")

        def windows():
            output = subprocess.check_output([str(probe), str(pid)], text=True, timeout=4)
            return tuple(map(int, output.split()))

        command("window", {"focus": True})
        wait_for(lambda: evaluate("!document.hidden && window.framesRendered > 20"))
        assert windows()[1] >= 2
        assert evaluate("""
            document.querySelector('#draft').value = 'draft kept across hiding';
            window.originalDocument = crypto.randomUUID();
            scrollTo(0, 820);
            true;
        """)
        def state():
            return evaluate("""({
                id: window.originalDocument, draft: document.querySelector('#draft').value,
                scroll: scrollY, frames: window.framesRendered,
                animation: document.querySelector('#animation').getAnimations()[0].playState,
                hidden: document.hidden
            })""")

        original = state()
        assert original["scroll"] == 820 and original["animation"] == "running"
        subprocess.run([str(probe), str(pid), "hide"], check=True, timeout=4)
        try:
            wait_for(lambda: windows() == (1, 0) and not command("geometry", {})["surfaces"])
        except TimeoutError as error:
            geometry = command("geometry", {})
            raise AssertionError(f"Hide state: {windows()}, root visible: {geometry['visible']}, "
                                 f"visible surfaces: {len(geometry['surfaces'])}, document hidden: {state()['hidden']}") from error
        wait_for(lambda: state()["hidden"])
        first = state()
        sleep(1.1)
        assert state()["frames"] == first["frames"], "Hidden renderer kept producing frames"

        command("window", {"focus": True})
        wait_for(lambda: windows()[0] == 0 and windows()[1] >= 2)
        def resumed():
            current = state()
            return current if not current["hidden"] and current["frames"] >= first["frames"] + 12 else None

        visible = wait_for(resumed)
        for key in ("id", "draft", "scroll", "animation"):
            assert visible[key] == original[key]
        return {"build": int(command("status", {})["build"]), "systemHide": True,
                "onScreenWindowsDuringHide": 0, "renderFramesDuringHide": 0,
                "originalDocumentDraftAndScroll": True, "foregroundAnimationResumed": True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    app = inspect_app(args.app)
    with TemporaryDirectory(prefix="taiga-visibility-proof-") as temporary:
        source = Path(temporary) / "WindowProbe.swift"
        source.write_text(WINDOW_PROBE)
        probe = source.with_suffix("")
        subprocess.run(["xcrun", "swiftc", str(source), "-o", str(probe)], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                report = exercise(app, f"http://127.0.0.1:{server.server_port}", probe)
            finally:
                server.shutdown()
    report["cleanNativeExit"] = True
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
