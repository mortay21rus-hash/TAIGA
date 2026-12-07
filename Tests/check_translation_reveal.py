"""Check translation of revealed content and website form hints."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import threading
import time

from check_webrtc import native_test_profile, wait_for

VISIBLE = "The museum is closed on Mondays. Admission is free for children."
ORIGINALS = {
    "detail": "The guide is available in the afternoon.",
    "attribute": "Tickets are sold at the entrance.",
    "class": "Please keep the door closed.",
    "popover": "Ask the staff about the next tour.",
    "shadow": "The shop accepts cash and credit cards.",
    "frame": "Children may visit the exhibition for free.",
}
DRAFT = "My unfinished note about the museum."
PROTECTED = "Keep this caption in English."
SEARCH_HINT = "Search for a painting in the museum."
DRAFT_HINT = "Write a note about your visit."
HIDDEN_HINT = "Enter the name of the exhibition."
UPDATED_HINT = "Which artist would you like to find?"
PROTECTED_HINT = "Leave this form hint in English."
LONG_PARAGRAPH = (
    "The observatory is open to visitors. "
    + "The museum was established to preserve the history of the city. " * 120
    + "The last tour of the submarine lasts 47 minutes."
)
REPLACEMENT_PARAGRAPH = LONG_PARAGRAPH.replace("the submarine lasts 47 minutes", "the harbour lasts 56 minutes")
PAGE = f"""<!doctype html><html lang="en"><title>Translation reveal</title>
<style>.closed {{ display:none }} #animation {{ height:8px }}</style>
<p id="initial">{VISIBLE}</p><div id="animation"></div>
<p id="article">{LONG_PARAGRAPH}</p>
<input id="search" type="search" placeholder="{SEARCH_HINT}">
<details id="details"><summary>Read more</summary><p id="detail">{ORIGINALS["detail"]}</p></details>
<div id="hidden" hidden><p id="attribute">{ORIGINALS["attribute"]}</p><p id="protected" translate="no">{PROTECTED}</p>
<input id="hiddenHint" placeholder="{HIDDEN_HINT}"></div>
<section id="collapsed" class="closed"><p id="class">{ORIGINALS["class"]}</p></section>
<section id="menu" popover><p id="popover">{ORIGINALS["popover"]}</p></section>
<div id="host"></div><textarea id="draft" placeholder="{DRAFT_HINT}"></textarea>
<div translate="no"><input id="protectedHint" placeholder="{PROTECTED_HINT}"></div>
<input id="password" type="password" placeholder="{PROTECTED_HINT}">
<input id="code" autocomplete="one-time-code" placeholder="{PROTECTED_HINT}">
<iframe id="child" src="/frame"></iframe>
<script>
  const host = document.getElementById("host");
  host.attachShadow({{mode:"open"}}).innerHTML = '<p id="shadow" style="display:none">{ORIGINALS["shadow"]}</p>';
  document.getElementById("draft").value = {json.dumps(DRAFT)};
  globalThis.fixtureArticleText = document.getElementById("article").firstChild;
</script>""".encode()
FRAME = f"""<!doctype html><html lang="en"><title>Inner translation</title>
<p>{VISIBLE}</p><section id="inside" hidden><p id="frame">{ORIGINALS["frame"]}</p></section>""".encode()


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = PAGE if self.path == "/" else FRAME if self.path == "/frame" else None
        if body is None:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(command, port):
    command("settings", {"autoTranslate": True})
    tab = command("open", {"url": f"http://127.0.0.1:{port}/"})["id"]

    def protocol(method, params=None):
        return command("cdp", {"tab": tab, "method": method, "params": params or {}})

    def read(expression, context=None):
        arguments = {"expression": expression, "returnByValue": True}
        if context is not None:
            arguments["contextId"] = context
        reply = protocol("Runtime.evaluate", arguments)
        assert "exceptionDetails" not in reply, reply.get("exceptionDetails")
        return reply["result"].get("value")

    def texts():
        return read("""(() => {
          const ids = ['detail','attribute','class','popover'];
          const values = Object.fromEntries(ids.map(id => [id, document.getElementById(id).textContent]));
          values.shadow = document.getElementById('host').shadowRoot.getElementById('shadow').textContent;
          values.frame = document.getElementById('child').contentDocument.getElementById('frame').textContent;
          return values;
        })()""")

    def status(operation="status"):
        return command("translate", {"tab": tab, "operation": operation})

    def hint(element):
        return read(f"document.getElementById({json.dumps(element)}).getAttribute('placeholder')")

    def russian(text):
        return bool(text and re.search("[А-Яа-яЁё]", text))

    def article():
        return read("document.getElementById('article').textContent")

    def complete_article(value, minutes):
        return russian(value[:160]) and russian(value[-160:]) and str(minutes) in value[-160:] and (
            "preserve the history" not in value)

    wait_for(lambda: (state := status())["translated"] and not state["translating"] and
             read("!!document.getElementById('child').contentDocument?.getElementById('frame')"))
    assert russian(read("document.getElementById('initial').textContent"))
    assert len(LONG_PARAGRAPH) > 6000 and complete_article(article(), 47), "A long paragraph stayed in the source language"
    assert russian(hint("search")) and russian(hint("draft")), "Visible form hints stayed in English"
    assert hint("hiddenHint") == HIDDEN_HINT
    assert all(hint(element) == PROTECTED_HINT for element in ("protectedHint", "password", "code"))
    assert texts() == ORIGINALS
    frame_id = protocol("Page.getFrameTree")["frameTree"]["frame"]["id"]
    world = protocol("Page.createIsolatedWorld", {"frameId": frame_id, "worldName": "TAIGA Translation"})["executionContextId"]
    assert read("""(() => {
      const translator = globalThis.__taigaPageTranslation, originalScan = translator.scan;
      let count = 0;
      translator.scan = (...args) => { ++count; return originalScan(...args); };
      globalThis.fixtureScanCount = () => count;
      return true;
    })()""", world)
    read("""(() => {
      const animated = document.getElementById('animation');
      let frame = 0;
      function tick() {
        animated.style.transform = 'translateX(' + (++frame % 40) + 'px)';
        document.documentElement.style.setProperty('--fixture-step', String(frame));
        requestAnimationFrame(tick);
      }
      globalThis.fixtureAnimationFrames = () => frame;
      requestAnimationFrame(tick);
      return true;
    })()""")
    time.sleep(4.3)
    animation_frames = read("fixtureAnimationFrames()")
    assert animation_frames >= 20
    assert read("fixtureScanCount()", world) == 0
    read("""(() => {
      document.getElementById('details').open = true;
      document.getElementById('hidden').hidden = false;
      document.getElementById('collapsed').classList.remove('closed');
      document.getElementById('menu').showPopover();
      document.getElementById('host').shadowRoot.getElementById('shadow').style.display = '';
      document.getElementById('child').contentDocument.getElementById('inside').hidden = false;
      return true;
    })()""")
    deadline = time.monotonic() + 14
    while time.monotonic() < deadline:
        rendered = texts()
        if all(russian(value) for value in rendered.values()) and russian(hint("hiddenHint")):
            break
        time.sleep(.25)
    else:
        untranslated = [kind for kind, value in rendered.items() if value == ORIGINALS[kind]]
        raise AssertionError(f"Visible sections kept the source text: {untranslated}")
    assert 1 <= read("fixtureScanCount()", world) <= 2
    before = hint("search")
    read(f"document.getElementById('search').placeholder = {json.dumps(UPDATED_HINT)}")
    read(f"fixtureArticleText.nodeValue = {json.dumps(REPLACEMENT_PARAGRAPH)}")
    wait_for(lambda: complete_article(article(), 56) and (updated := hint("search")) != before and russian(updated))
    assert read("document.getElementById('article').firstChild === fixtureArticleText && "
                "document.getElementById('article').childNodes.length === 1")
    assert read("document.getElementById('draft').value") == DRAFT
    assert read("document.getElementById('protected').textContent") == PROTECTED
    read("document.getElementById('hiddenHint').removeAttribute('placeholder')")
    assert not status("original")["translated"]
    assert texts() == ORIGINALS and read("document.getElementById('initial').textContent") == VISIBLE
    assert article() == REPLACEMENT_PARAGRAPH
    assert hint("search") == UPDATED_HINT and hint("draft") == DRAFT_HINT and hint("hiddenHint") is None
    assert read("document.getElementById('draft').value") == DRAFT
    return {
        "build": int(command("status", {})["build"]), "visibleSectionsTranslated": sorted(rendered),
        "decorativeAnimationFrames": animation_frames, "decorativeAnimationScanCount": 0,
        "formHintsTranslated": True, "updatedHintTranslated": True, "removedHintStayedRemoved": True,
        "longParagraphTranslatedThroughLastSentence": True, "updatedLongTextRestoredExactly": True,
        "draftExact": True, "noTranslateExact": True, "passwordAndCodeHintsExact": True,
        "originalRestored": True,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, foreground=True) as (command, _):
                result = check(command, server.server_port)
        finally:
            server.shutdown()
    result["cleanNativeExit"] = True
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))
