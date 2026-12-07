"""Exercise local navigation and download protection against an owned loopback server."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
from urllib.parse import urlsplit

from check_webrtc import native_test_profile, wait_for


LISTED = "taiga-threat-fixture.localhost"
CHILD = f"child.{LISTED}"
NEIGHBOR = f"ok-{LISTED}"
DOWNLOAD_PAYLOAD = b"Owned local file for TAIGA download protection\n"
EXTENSION_NAME = "Owned Download Fixture"


class FixtureServer(ThreadingHTTPServer):
    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.received = []

    def url(self, host, path):
        return f"http://{host}:{self.server_port}{path}"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        host = self.headers["Host"].rsplit(":", 1)[0].lower().rstrip(".")
        self.server.received.append((host, path))
        if path == "/redirect":
            self.send_response(302)
            self.send_header("Location", self.server.url(CHILD, "/redirect-target"))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path == "/download-redirect":
            self.send_response(302)
            self.send_header("Location", self.server.url(CHILD, "/blocked.bin"))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path in ("/allowed.bin", "/blocked.bin"):
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", f'attachment; filename="{path[1:]}"')
            self.send_header("Content-Length", str(len(DOWNLOAD_PAYLOAD)))
            self.end_headers()
            try:
                self.wfile.write(DOWNLOAD_PAYLOAD)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        body = '<!doctype html><title>Protection fixture</title><textarea id="draft"></textarea>'
        if path == "/frames":
            body += (
                f'<iframe src="{self.server.url(LISTED, "/embedded")}"></iframe>'
                f'<iframe src="{self.server.url(NEIGHBOR, "/allowed-frame")}"></iframe>'
            )
        if path == "/download-page":
            body += '<a id="allowed" href="/allowed.bin" download>Save the local file</a>'
        data = body.encode()
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass


def exercise(app, server):
    root = None

    def remember(profile):
        nonlocal root
        root = profile
        extension = profile / "Extensions" / "OwnedDownload"
        extension.mkdir(parents=True)
        (extension / "manifest.json").write_text(json.dumps({
            "manifest_version": 3, "name": EXTENSION_NAME, "version": "1.0",
            "permissions": ["downloads"],
        }))
        (extension / "fixture.html").write_text('<!doctype html><title>Owned download extension</title>')
        (profile / "extensions.json").write_text(json.dumps([str(extension)]))

    def seed():
        folder = root / "ThreatProtection"
        folder.mkdir()
        (folder / "domains.txt").write_text(
            "# Title: HaGeZi's Threat Intelligence Feeds - mini version (fixture)\n"
            "# Number of entries: 1\n"
            f"{LISTED}\n"
        )

    with native_test_profile(app, prepare_profile=remember, foreground=True) as (command, restart):
        def protection(operation="status"):
            return command("cdp", {"method": "TAIGA.threatProtection", "params": {"operation": operation}})

        def evaluate(tab, expression):
            return command("evaluate", {"tab": tab, "expression": expression})

        def assert_blocked(tab, host, previous):
            wait_for(lambda: any(row["id"] == tab and row["blockedHost"] == host
                                 and row["url"] == previous for row in command("tabs", {})))
            state = command("geometry", {"diagnostics": True})
            assert state["threatWarningVisible"] and not state["surfaces"]
            try:
                evaluate(tab, "document.title")
            except RuntimeError as error:
                assert "заблокирован" in str(error)
            else:
                raise AssertionError("A page command was accepted behind the warning")

        assert protection()["enabled"] and protection()["activeDomains"] == 0
        frame_page = server.url(NEIGHBOR, "/frames")
        tab = command("open", {"url": frame_page})["id"]
        wait_for(lambda: (LISTED, "/embedded") in server.received
                 and (NEIGHBOR, "/allowed-frame") in server.received)
        original = server.url(LISTED, "/direct")
        command("navigate", {"tab": tab, "url": original})
        wait_for(lambda: (LISTED, "/direct") in server.received)
        wait_for(lambda: evaluate(tab, "location.pathname === '/direct' && document.readyState === 'complete'"))

        first_block_request = len(server.received)
        restart(before_launch=seed)
        assert protection()["activeDomains"] == 1
        assert_blocked(tab, LISTED, "taiga://newtab")

        safe = server.url(NEIGHBOR, "/safe")
        command("navigate", {"tab": tab, "url": safe})
        wait_for(lambda: evaluate(tab, "location.pathname === '/safe' && !!document.querySelector('#draft')"))
        evaluate(tab, "document.querySelector('#draft').value='unsent fixture draft'")

        command("navigate", {"tab": tab, "url": original})
        assert_blocked(tab, LISTED, safe)
        protection("dismiss")
        assert evaluate(tab, "document.querySelector('#draft').value") == "unsent fixture draft"

        command("navigate", {"tab": tab, "url": server.url(NEIGHBOR, "/redirect")})
        assert_blocked(tab, CHILD, safe)
        assert (NEIGHBOR, "/redirect") in server.received[first_block_request:]

        command("navigate", {"tab": tab, "url": frame_page})
        wait_for(lambda: (NEIGHBOR, "/allowed-frame") in server.received[first_block_request:])
        wait_for(lambda: evaluate(tab, "location.pathname === '/frames' && document.readyState === 'complete'"))
        assert not command("geometry", {"diagnostics": True})["threatWarningVisible"]
        assert not any(host in (LISTED, CHILD) for host, _ in server.received[first_block_request:])

        folder = root / "OwnedDownloads"
        folder.mkdir()
        assert command("download_settings", {"operation": "update", "directory": str(folder),
                                             "askWhereToSave": False})["directory"] == str(folder)
        command("navigate", {"tab": tab, "url": server.url(NEIGHBOR, "/download-page")})
        wait_for(lambda: evaluate(tab, '!!document.getElementById("allowed")'))
        evaluate(tab, 'document.getElementById("allowed").click(); true')
        wait_for(lambda: any(item["complete"] and item["name"] == "allowed.bin" for item in command("downloads", {})))
        assert (folder / "allowed.bin").read_bytes() == DOWNLOAD_PAYLOAD
        evaluate(tab, 'document.getElementById("draft").value = "download fixture draft"')

        extension = wait_for(lambda: next((row for row in command("extensions", {})["extensions"]
                                           if row["name"] == EXTENSION_NAME and row["enabled"]), None))
        source = "chrome-extension://" + extension["id"] + "/fixture.html"
        extension_tab = command("open", {"url": source})["id"]

        def extension_evaluate(expression):
            reply = command("cdp", {"tab": extension_tab, "method": "Runtime.evaluate", "params": {
                "expression": expression, "awaitPromise": True, "returnByValue": True,
            }})
            assert "exceptionDetails" not in reply, "The owned extension could not execute its download"
            return reply["result"].get("value")

        wait_for(lambda: extension_evaluate('document.title === "Owned download extension" && !!chrome.downloads'))
        for label, host, route, listed in (
            ("allowed-extension", NEIGHBOR, "/allowed.bin", None),
            ("direct", LISTED, "/blocked.bin", LISTED),
            ("redirected", NEIGHBOR, "/download-redirect", CHILD),
        ):
            args = json.dumps({"url": server.url(host, route), "filename": label + ".bin"})
            identifier = extension_evaluate("chrome.downloads.download(" + args + ").catch(error=>({error:error.message}))")
            if isinstance(identifier, int):
                def terminal():
                    state = extension_evaluate(f"chrome.downloads.search({{id:{identifier}}}).then(rows=>rows[0]?.state)")
                    return state if state in ("complete", "interrupted") else None
                assert wait_for(terminal) == ("interrupted" if listed else "complete"), label
            else:
                assert listed and isinstance(identifier, dict) and identifier.get("error"), label
            if listed:
                wait_for(lambda: protection().get("lastBlockedDownloadHost") == listed)
                assert not (folder / (label + ".bin")).exists()
                assert protection("dismiss_download").get("lastBlockedDownloadHost") is None
            else:
                assert (folder / (label + ".bin")).read_bytes() == DOWNLOAD_PAYLOAD
        assert (NEIGHBOR, "/download-redirect") in server.received
        assert command("activate", {"tab": tab})["id"] == tab
        assert evaluate(tab, 'document.getElementById("draft").value') == "download fixture draft"
        wait_for(lambda: sorted(file.name for file in folder.iterdir()) == ["allowed-extension.bin", "allowed.bin"])

        return {
            "build": int(command("status", {})["build"]),
            "ordinaryAndEmbeddedFixtureReachableWithoutList": True,
            "listedRestoredPageBlocked": True,
            "blockedDirectAndRedirectedRequests": True,
            "blockedChildFrameRequest": True,
            "similarUnlistedDomainAllowed": True,
            "onlyOwnedLoopbackTargets": True,
            "nativeWarningVisible": True,
            "returnKeptDraft": True,
            "allowedDownloadBytesMatch": True,
            "extensionDirectAndRedirectedBlockedBeforeFileSave": True,
            "downloadWarningKeptDocumentAndDraft": True,
            "listedDownloadRequestsReachedServer": sum(
                host in (LISTED, CHILD) and path == "/blocked.bin" for host, path in server.received
            ),
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    with FixtureServer() as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            report = exercise(args.app, server)
        finally:
            server.shutdown()
    report["cleanNativeExit"] = True
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
