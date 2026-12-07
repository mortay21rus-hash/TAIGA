"""Exercise compact MCP controls through the native browser in an isolated profile."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Barrier, Thread

from check_webrtc import native_test_profile, wait_for

PASSWORD_FIXTURE = "opaque-qa-secret-5091"
CONTEXTS = ("root", "same", "cross", "nested")


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        page = self.path.lstrip("/") or "root"
        if page not in (*CONTEXTS, "mini", "after"):
            self.send_error(404)
            return
        port = self.server.server_port
        children = ""
        if page == "root":
            children = f"""
              <iframe style="margin:12px;display:block;width:410px;height:100px" src="/same"></iframe>
              <iframe id="cross" style="margin:18px;display:block;width:420px;height:280px;transform:scale(.88) rotate(4deg)"
                src="http://localhost:{port}/cross"></iframe>
              <a href="/after">Open next fixture</a>
              <label>Stored password<input type="password" value="{PASSWORD_FIXTURE}"></label>
              <label>Enabled checkbox<input type="checkbox" checked></label>
              <button disabled>Unavailable</button>
              <label>Delivery regions<select id="regions" multiple>
               <option value="east">East</option><option value="west">West</option>
               <option value="north">North</option></select></label>
            """ + "".join(f"<p>Static sample content {index}</p>" for index in range(800))
        elif page == "cross":
            children = f'<iframe style="width:350px;height:120px;margin:12px;border:4px solid gray" src="http://127.0.0.1:{port}/nested"></iframe>'
        state = json.dumps(page)
        body = f"""<!doctype html><html lang="ru"><title>{page}</title>
          <script>
            globalThis.ownedEvents = [];
            addEventListener("message", event => {{ if(event.data?.fixture) ownedEvents.push(event.data); }});
          </script>
          <button id="button" style="padding:15px"><span>Activate {page}</span></button>
          <label>Value {page}<input id="field" value="initial"></label>
          <label>Delivery {page}<select id="delivery">
           <option value="standard">Standard</option><option value="express-a">Express</option>
           <optgroup label="Unavailable delivery" disabled><option value="blocked">Blocked</option></optgroup>
           <option value="express-b">Express</option></select></label>
          <script>
            document.getElementById('button').addEventListener('mousedown', event =>
              top.postMessage({{fixture:{state},kind:"pointer",trusted:event.isTrusted}}, "*"));
            document.getElementById('field').addEventListener('input', event =>
              top.postMessage({{fixture:{state},kind:"input",trusted:event.isTrusted,text:event.target.value}}, "*"));
            for (const type of ['input', 'change']) document.getElementById('delivery').addEventListener(type, event =>
              top.postMessage({{fixture:{state},kind:'select-'+type,value:event.target.value}}, "*"));
          </script>{children}""".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(command, port):
    command("settings", {"autoTranslate": False})
    tab = command("open", {"url": f"http://127.0.0.1:{port}/"})["id"]

    def control(method, params=None, target=tab):
        return command("cdp", {"tab": target, "method": method, "params": params or {}})

    def value(expression, target=tab):
        return control("Runtime.evaluate", {"expression": expression, "returnByValue": True}, target)["result"].get("value")

    def listing(target=tab, **filters):
        return control("TAIGA.elements", {"operation": "list", **filters}, target)

    def action(snapshot, name, operation="click", target=tab, **fields):
        item = next(row for row in snapshot["elements"] if row["name"] == name)
        return control("TAIGA.elements", {"operation": operation, "snapshot": snapshot["snapshot"],
                                          "ref": item["ref"], **fields}, target)

    def refused(run):
        try:
            run()
        except RuntimeError as error:
            return str(error)
        raise AssertionError("The browser acted on a stale or blocked element")

    wait_for(lambda: value("document.readyState === 'complete' && Array.isArray(ownedEvents)"))
    raw = command("snapshot", {"tab": tab})

    def full_listing():
        result = listing()
        names = {row["name"] for row in result["elements"]}
        return result if {f"Activate {name}" for name in CONTEXTS} <= names else None

    snapshot = wait_for(full_listing)
    assert snapshot["framesInspected"] == len(CONTEXTS) and not snapshot["partial"]
    raw_bytes = len(json.dumps(raw, ensure_ascii=False, separators=(",", ":")).encode())
    compact = json.dumps(snapshot, ensure_ascii=False, separators=(",", ":"))
    compact_bytes = len(compact.encode())
    assert compact_bytes * 15 < raw_bytes and PASSWORD_FIXTURE not in compact
    assert any(row["name"] == "Unavailable" and not row["enabled"] for row in snapshot["elements"])
    checkbox = next(row for row in snapshot["elements"] if row["name"] == "Enabled checkbox")
    assert checkbox["state"]["checked"] in (True, "true")
    proof = {"build": int(command("status", {})["build"]), "rawBytes": raw_bytes,
             "compactBytes": compact_bytes, "passwordValueExcluded": True, "frames": {}}
    for page in CONTEXTS:
        try:
            assert action(snapshot, f"Activate {page}")["performed"]
            text = f"Проверка {page}"
            assert action(snapshot, f"Value {page}", "fill", text=text)["performed"]
            predicate = json.dumps({"fixture": page, "kind": "input", "trusted": True, "text": text})
            wait_for(lambda: value(f"ownedEvents.some(e=>Object.entries({predicate}).every(([k,v])=>e[k]===v))"))
            assert value(f"ownedEvents.some(e=>e.fixture==={json.dumps(page)} && e.kind==='pointer' && e.trusted)")
        except Exception as error:
            raise RuntimeError(f"Native interaction failed in fixture frame {page}: {error}") from error
        proof["frames"][page] = {"trustedPointer": True, "trustedExactReplacement": True}

    def choices(name, **fields):
        return action(snapshot, name, "options", **fields)

    def select(name, options, refs):
        return action(snapshot, name, "select", optionSnapshot=options["optionSnapshot"], choices=refs)

    root_options = choices("Delivery root")
    assert [o["label"] for o in root_options["options"]] == ["Standard", "Express", "Blocked", "Express"]
    standard, first_express, disabled, second_express = root_options["options"]
    assert standard["selected"] and not disabled["enabled"]
    refused(lambda: select("Delivery root", root_options, [disabled["ref"]]))
    assert value("document.getElementById('delivery').value") == "standard"
    assert select("Delivery root", root_options, [second_express["ref"]])["changed"]
    assert value("document.getElementById('delivery').value") == "express-b"
    wait_for(lambda: value("ownedEvents.filter(e=>e.fixture==='root' && e.kind.startsWith('select-')).length") == 2)
    assert not select("Delivery root", root_options, [second_express["ref"]])["changed"]
    assert value("ownedEvents.filter(e=>e.fixture==='root' && e.kind.startsWith('select-')).length") == 2
    value("document.getElementById('delivery').options[1].value = 'changed-at-same-index'; true")
    refused(lambda: select("Delivery root", root_options, [first_express["ref"]]))
    assert value("document.getElementById('delivery').value") == "express-b"

    nested_options = choices("Delivery nested")
    assert select("Delivery nested", nested_options, [nested_options["options"][1]["ref"]])["selectionConfirmed"]
    wait_for(lambda: value("ownedEvents.some(e=>e.fixture==='nested' && e.kind==='select-change' && e.value==='express-a')"))
    value("""(() => {
      const regions = document.getElementById('regions');
      for (let i = 0; i < 170; ++i) regions.add(new Option('Region ' + i, 'region-' + i));
      return true;
    })()""")
    regions = choices("Delivery regions")
    assert regions["multiple"] and regions["nextOffset"] == 160
    last_page = choices("Delivery regions", optionSnapshot=regions["optionSnapshot"], offset=regions["nextOffset"])
    assert last_page["nextOffset"] is None and last_page["options"][-1]["label"] == "Region 169"
    assert select("Delivery regions", regions, [regions["options"][0]["ref"], last_page["options"][-1]["ref"]])["changed"]
    assert value("Array.from(document.getElementById('regions').selectedOptions,o=>o.value)") == ["east", "region-169"]
    assert select("Delivery regions", regions, [])["changed"]

    assert action(snapshot, "Value root", "fill", text="")["performed"]
    assert value("document.getElementById('field').value") == ""
    root_press = "ownedEvents.filter(e=>e.kind==='pointer' && e.fixture==='root').length"
    previous_root_presses = value(root_press)
    value("""document.getElementById('button').addEventListener('mousemove', () => {
        const deadline = performance.now() + 150;
        while (performance.now() < deadline) {}
    }, {once: true}); true""")
    simultaneous = Barrier(2, timeout=5)

    def overlapping_click():
        simultaneous.wait()
        try:
            return action(snapshot, "Activate root")["performed"]
        except RuntimeError as error:
            assert "предыдущего действия" in str(error)
            return False

    with ThreadPoolExecutor(max_workers=2) as workers:
        assert sorted(workers.map(lambda _: overlapping_click(), range(2))) == [False, True]
    wait_for(lambda: value(root_press) == previous_root_presses + 1)

    value("""(() => {
        const overlay = document.createElement('div');
        overlay.id = 'cover';
        overlay.style.cssText = 'position:fixed;inset:0;z-index:1000;background:rgba(250,250,250,.4)';
        document.body.append(overlay);
        return true;
    })()""")
    cross_press = "ownedEvents.filter(e=>e.kind==='pointer' && e.fixture==='cross').length"
    count = value(cross_press)
    assert "перекрыт" in refused(lambda: action(snapshot, "Activate cross"))
    assert count == value(cross_press)
    covered = choices("Delivery root")
    assert "перекрыт" in refused(lambda: select("Delivery root", covered, [covered["options"][0]["ref"]]))
    assert value("document.getElementById('delivery').value") == "express-b"
    value("document.getElementById('cover').remove(); true")
    value("document.getElementById('button').setAttribute('aria-label', 'New action'); true")
    assert "изменил" in refused(lambda: action(snapshot, "Activate root"))
    filtered = listing(role="button", name="New action")
    assert [row["name"] for row in filtered["elements"]] == ["New action"]

    catalog = command("miniapps", {"operation": "add", "title": "Owned mini", "url": f"http://127.0.0.1:{port}/mini"})
    mini = next(row["id"] for row in catalog["apps"] if row["title"] == "Owned mini")
    command("miniapps", {"operation": "open", "id": mini})
    mini_tab = wait_for(lambda: next((row["tab"] for row in command("miniapps", {})["apps"]
                                    if row["id"] == mini and row["live"]), None))
    def mini_listing():
        reply = listing(mini_tab)
        return reply if any(row["name"] == "Activate mini" for row in reply["elements"]) else None

    mini_snapshot = wait_for(mini_listing)
    assert action(mini_snapshot, "Activate mini", target=mini_tab)["performed"]
    assert action(mini_snapshot, "Value mini", "fill", target=mini_tab, text="Проверка панели")["performed"]
    assert value("document.getElementById('field').value", mini_tab) == "Проверка панели"
    refused(lambda: action(mini_snapshot, "Activate mini", target=tab))
    command("miniapps", {"operation": "remove", "id": mini})

    snapshot = listing()
    assert action(snapshot, "Open next fixture")["performed"]
    wait_for(lambda: value("location.pathname") == "/after")
    refused(lambda: action(snapshot, "Open next fixture"))
    command("window", {"hide": True})
    wait_for(lambda: command("geometry", {})["appHidden"])
    hidden = listing(role="combobox", name="Delivery after")
    available = action(hidden, "Delivery after", "options")
    assert action(hidden, "Delivery after", "select", optionSnapshot=available["optionSnapshot"],
                  choices=[available["options"][1]["ref"]])["selectionConfirmed"]
    assert command("geometry", {})["appHidden"]
    proof.update({"overlaidCrossFrameRejected": True, "staleLabelRejected": True, "profileMiniAppWorked": True, "checkboxStateRetained": True,
                  "nativeSelectOptionsListed": True, "exactAndMultipleOptionsSelected": True,
                  "staleAndDisabledOptionsRejected": True, "nestedSelectChangeReachedPage": True,
                  "multiSelectAcrossOptionPages": True, "hiddenSelectKeptWindowHidden": True, "coveredSelectRejected": True,
                  "overlappingClicksKeptSeparate": True,
                  "linksNavigateAndInvalidateSnapshot": True, "emptyTextClears": True})
    return proof


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, foreground=True) as (command, _):
                result = check(command, server.server_port)
        finally:
            server.shutdown()
    result["cleanNativeExit"] = True
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))
