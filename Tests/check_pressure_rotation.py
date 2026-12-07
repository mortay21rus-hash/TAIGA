"""An ongoing macOS memory-pressure episode must reach later eligible tabs."""
import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
from time import sleep

from check_media_playback import FixtureServer, wait_until
from check_webrtc import native_test_profile

PROTECTED = b"""<!doctype html><title>Protected draft</title><input aria-label="Draft">
<script>window.addEventListener('beforeunload', () => {});</script>"""
RELEASABLE = b"<!doctype html><title>Releasable document</title><main>Known fixture</main>"
DRAFT = "keep this draft"
HEAP_MIB = 48


def check(command, port, result):
    command("settings", {"sleepMinutes": 15, "autoTranslate": False})
    anchor = next(row["id"] for row in command("tabs", {}) if row["active"])

    def tabs():
        return {row["id"]: row for row in command("tabs", {})}

    def evaluate(tab, expression):
        return command("evaluate", {"tab": tab, "expression": expression})

    def open_page(url):
        tab = command("open", {"url": url})["id"]
        wait_until(lambda: not tabs()[tab]["loading"] and
                   evaluate(tab, "location.href === " + json.dumps(url) +
                            " && document.readyState === 'complete'"))
        return tab

    protected = []
    for position in range(9):
        tab = open_page(f"http://127.0.0.1:{port}/draft-{position}")
        protected.append(tab)
        if position == 0:
            evaluate(tab, "document.querySelector('input').focus()")
            command("cdp", {"tab": tab, "method": "Input.insertText", "params": {"text": DRAFT}})
            assert evaluate(tab, "document.querySelector('input').value") == DRAFT
    url = f"http://localhost:{port}/releasable"
    candidate = open_page(url)
    assert evaluate(candidate, f"""(() => {{
        window.pressureFixtureBytes = new Uint8Array({HEAP_MIB} * 1024 * 1024);
        for (let i = 0; i < pressureFixtureBytes.length; i += 4096) pressureFixtureBytes[i] = 1;
        return pressureFixtureBytes.length;
    }})()""") == HEAP_MIB * 1024 * 1024
    command("activate", {"tab": anchor})

    def pressure(level):
        return command("memory", {"operation": "pressure_fixture", "level": level, "diagnostics": True})

    def quiet():
        current = command("memory", {"diagnostics": True})
        return not current["inspecting"] and not current["pressurePending"]

    def assert_protected():
        current = tabs()
        assert all(current[tab]["live"] and not current[tab]["discarded"] and
                   not current[tab]["frozen"] for tab in protected)

    try:
        # Critical pressure applies to documents which have been idle for 30 s.
        sleep(31)
        assert pressure("critical")["pressureMonitoring"]
        wait_until(quiet, timeout=12)
        assert_protected()
        assert not tabs()[candidate]["discarded"], "One sweep must respect the inspection budget"
        print("First bounded pressure sweep kept the ten documents", flush=True)

        # The production queue allows another pass after 60 s under pressure.
        # Sleep's normal timer can deliver that pass before the explicit event.
        sleep(61)
        pressure("critical")
        wait_until(quiet, timeout=12)
        assert_protected()
        result["laterTabDiscarded"] = tabs()[candidate]["discarded"]
        result["protectedTabs"] = len(protected)
        if not result["laterTabDiscarded"]:
            controls = command("memory", {"operation": "trim", "tab": candidate})["results"]
            result["manualControlCanDiscard"] = controls[0]["action"] == "discarded"
            assert result["manualControlCanDiscard"], "The fixture's later tab was ineligible"
            raise AssertionError("The second memory-pressure sweep never reached an eligible tab")

    finally:
        pressure("normal")

    command("activate", {"tab": candidate})
    wait_until(lambda: evaluate(candidate, """document.readyState === 'complete' &&
        document.wasDiscarded && window.pressureFixtureBytes === undefined"""))
    assert evaluate(candidate, "location.href") == url
    command("activate", {"tab": protected[0]})
    assert evaluate(protected[0], "document.querySelector('input').value") == DRAFT
    result.update({"protectedDraftPreserved": True, "originalAddressRestored": True,
                   "discardedDocumentReplaced": True, "releasedFixtureHeapMiB": HEAP_MIB})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    files = {f"/draft-{i}": ("text/html", PROTECTED) for i in range(9)}
    files["/releasable"] = ("text/html", RELEASABLE)
    server = ThreadingHTTPServer(("127.0.0.1", 0), partial(FixtureServer, files=files))
    Thread(target=server.serve_forever, daemon=True).start()
    result = {"complete": False}
    try:
        with native_test_profile(args.app, foreground=True) as (command, _):
            result["build"] = command("status", {})["build"]
            check(command, server.server_port, result)
        result["complete"] = True
    finally:
        server.shutdown()
        server.server_close()
        if args.report:
            previous = json.loads(args.report.read_text()) if args.report.exists() else {}
            previous[result.get("build", "launch")] = result
            args.report.write_text(json.dumps(previous, indent=2) + "\n")
        print(json.dumps(result), flush=True)


if __name__ == "__main__":
    main()
