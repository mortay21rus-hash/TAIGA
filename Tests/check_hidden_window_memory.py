"""Verify the selected tab sleeps only while its browser window is hidden."""

import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
from threading import Thread
from time import sleep

from check_media_playback import FixtureServer, media_fixtures
from check_webrtc import native_test_profile, wait_for


PAGE = b"""<!doctype html><meta charset="utf-8"><title>Hidden window memory</title>
<textarea id="draft" aria-label="Owned hidden draft"></textarea><div style="height:2800px"></div>
<script>
window.stamp = crypto.randomUUID();
window.trustedInputs = 0;
document.querySelector('#draft').addEventListener('input', e => {
  if (e.isTrusted) trustedInputs++;
});
let tick = 0;
setInterval(() => console.info('taiga-window-tick', ++tick), 250);
</script>
"""


def exercise(command, origin, report):
    def open_page(path, ready):
        tab = command("open", {"url": origin + path})["id"]
        wait_for(lambda: evaluate(tab, ready))
        return tab

    def evaluate(tab, expression):
        return command("evaluate", {"tab": tab, "expression": expression})

    def window(**fields):
        return command("cdp", {"method": "TAIGA.window", "params": fields})

    def hide():
        window(hide=True)
        wait_for(lambda: window()["appHidden"])

    def selected_state(tab):
        return next(row for row in command("tabs", {}) if row["id"] == tab)

    def trim(tab):
        return command("memory", {"tab": tab, "operation": "trim", "diagnostics": True})["results"][0]

    def last_tick(tab):
        events = command("events", {"tab": tab})
        for event in reversed(events):
            if event["method"] != "Runtime.consoleAPICalled":
                continue
            args = event["params"]["args"]
            if len(args) == 2 and args[0].get("value") == "taiga-window-tick":
                return args[1]["value"]
        return 0

    plain = open_page("/plain", "Boolean(window.stamp)")
    window(focus=True)
    report["visible"] = trim(plain)
    assert report["visible"]["action"] == "protected", report["visible"]
    original = evaluate(plain, "scrollTo(0, 700); history.replaceState({owned:true}, ''); [stamp, scrollY, history.state]")
    command("events", {"tab": plain, "start": True})
    hide()
    wait_for(lambda: evaluate(plain, "document.hidden"))
    before_sleep = last_tick(plain)
    wait_for(lambda: last_tick(plain) > before_sleep)
    report["hidden"] = trim(plain)
    assert report["hidden"]["action"] == "frozen", report["hidden"]
    asleep = selected_state(plain)
    assert asleep["active"] and asleep["live"] and asleep["frozen"] and not asleep["discarded"], asleep["frozen"]
    sleep(.25)
    before, duration = last_tick(plain), 3.2
    sleep(duration)
    assert last_tick(plain) == before, "The selected hidden page kept running its timer"
    report["frozenTimerSampleSeconds"] = duration
    assert not window(focus=True)["appHidden"]
    wait_for(lambda: last_tick(plain) > before)
    assert not selected_state(plain)["frozen"]
    assert evaluate(plain, "[stamp, scrollY, history.state]") == original
    report["sameDocumentScrollAndHistoryOnShow"] = True

    hide()
    wait_for(lambda: evaluate(plain, "document.hidden"))
    second = trim(plain)
    assert second["action"] == "frozen", second
    command("cdp", {"method": "DOM.getDocument", "tab": plain})
    assert not selected_state(plain)["frozen"] and window()["appHidden"]
    assert evaluate(plain, "[stamp, scrollY, history.state]") == original
    report["nativeControlWokeSameDocumentWhileHidden"] = True

    def elements(**params):
        return command("cdp", {"tab": plain, "method": "TAIGA.elements", "params": params})

    snapshot = elements(operation="list", name="Owned hidden draft")
    field = next(row for row in snapshot["elements"] if row["name"] == "Owned hidden draft")
    assert elements(operation="fill", snapshot=snapshot["snapshot"], ref=field["ref"], text="Hidden draft")["performed"]
    assert evaluate(plain, "[stamp, document.querySelector('#draft').value, trustedInputs]") == [original[0], "Hidden draft", 1]
    assert window()["appHidden"]
    report["trustedInputReachedHiddenDocumentOnce"] = True

    window(focus=True)
    draft = open_page("/plain?draft", "Boolean(window.stamp)")
    evaluate(draft, "document.querySelector('#draft').focus(); true")
    command("cdp", {"tab": draft, "method": "Input.insertText", "params": {"text": "Owned draft"}})
    hide()
    wait_for(lambda: evaluate(draft, "document.hidden && document.querySelector('#draft').value === 'Owned draft'"))
    report["draft"] = trim(draft)
    assert report["draft"]["action"] == "protected" and report["draft"]["reason"] == "page-activity", report["draft"]
    window(focus=True)

    video = open_page("/?codec=h264", "Boolean(window.probe) && !document.hidden")
    assert evaluate(video, "document.querySelector('video').loop = true; true")
    point = evaluate(video, "(() => {const r=document.querySelector('#play').getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()")
    for event in ("mousePressed", "mouseReleased"):
        command("cdp", {"tab": video, "method": "Input.dispatchMouseEvent",
                        "params": {"type": event, "button": "left", "clickCount": 1, **point}})
    wait_for(lambda: evaluate(video, "probe.read().time > 1 && probe.read().frames > 10"))
    hide()
    first = wait_for(lambda: evaluate(video, "document.hidden ? probe.read() : null"))
    report["video"] = trim(video)
    assert report["video"]["action"] == "protected" and report["video"]["reason"] == "page-activity", report["video"]
    assert evaluate(video, f"!probe.read().paused && probe.read().time > {first['time']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        parser.error("ffmpeg is needed for the H.264 fixture")
    report = {}
    with TemporaryDirectory(prefix="taiga-hidden-window-") as directory:
        files = media_fixtures(Path(directory), ffmpeg)
        files["/plain"] = ("text/html; charset=utf-8", PAGE)
        server = ThreadingHTTPServer(("127.0.0.1", 0), partial(FixtureServer, files=files))
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with native_test_profile(args.app, foreground=True) as (command, _restart):
                report["build"] = command("status", {})["build"]
                exercise(command, f"http://127.0.0.1:{server.server_port}", report)
            report["cleanNativeExit"] = True
        finally:
            server.shutdown()
            server.server_close()
            if args.report:
                args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
