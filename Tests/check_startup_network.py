"""Observe the browser network service from process launch in a fresh development profile."""
import argparse
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Event, Thread
from time import monotonic, sleep
from urllib.parse import urlsplit
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from update_platform import executable_owners, inspect_app, running_owner
from check_webrtc import assert_clean_native_exit


MAX_CAPTURE = 12 * 1024 * 1024


def wait_until(read, timeout=30):
    deadline = monotonic() + timeout
    while monotonic() < deadline:
        try:
            value = read()
            if value:
                return value
        except (OSError, RuntimeError):
            pass
        sleep(0.15)
    raise TimeoutError("Timed out waiting for the native fixture")


def summarize(log, marker):
    if not 0 < log.stat().st_size <= MAX_CAPTURE:
        raise RuntimeError("Unexpected NetLog size")
    trace = json.loads(log.read_bytes())
    events = trace["events"]
    start_job = trace["constants"]["logEventTypes"]["URL_REQUEST_START_JOB"]
    control = [int(event["time"]) for event in events
               if event["type"] == start_job and marker in event.get("params", {}).get("url", "")]
    if not control:
        raise RuntimeError("NetLog missed the local control request")
    first_control = min(control)
    requests = Counter()
    for event in events:
        if event["type"] != start_job or int(event["time"]) >= first_control:
            continue
        url = urlsplit(event.get("params", {}).get("url", ""))
        if url.scheme in {"https", "http"} and url.hostname not in {None, "127.0.0.1", "::1", "localhost"}:
            requests[url.hostname] += 1
    return {"events": len(events), "loopbackControlInNetLog": True,
            "externalBrowserRequestsBeforeControl": dict(sorted(requests.items()))}


def check(app, directory, seconds, *, google_search=False):
    profile = directory / "profile"
    profile.mkdir(mode=0o700)
    if google_search:
        (profile / 'preferences.json').write_text(json.dumps({'searchEngine': 'google'}))
    log = directory / "netlog.json"
    marker = "/taiga-startup-control-" + uuid4().hex
    received = Event()
    suite = f"app.taiga.qa.startup.{uuid4().hex}"

    class ControlPage(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def do_GET(self):
            if self.path != marker:
                self.send_error(404)
                return
            self.send_response(204)
            self.end_headers()
            received.set()

    server = ThreadingHTTPServer(("127.0.0.1", 0), ControlPage)
    Thread(target=server.serve_forever, daemon=True).start()
    command = None
    try:
        start = monotonic()
        subprocess.run(["open", "-gn", "--env", f"TAIGA_DATA_DIR={profile}", "--env",
                        f"TAIGA_DEFAULTS_SUITE={suite}", "-a", str(app.path),
                        "--args", f"--log-net-log={log}"], check=True)
        command = wait_until(lambda: running_owner(app, profile)).control.command
        if command("geometry", {}).get("keychainUIBlocked") is not True:
            raise RuntimeError("Protected-storage interaction is not blocked")
        search_engine = command('settings', {}).get('searchEngine')
        if google_search and search_engine != 'google':
            raise RuntimeError('The fixture did not restore Google as its chosen search engine')
        def catalog():
            status = command("extensions", {})
            return status["extensions"] if status.get("available") else None

        extensions = wait_until(catalog)
        if len(extensions) != 1 or not extensions[0]["enabled"]:
            raise RuntimeError("Expected only the enabled bundled extension")
        if any(urlsplit(tab["url"]).scheme in {"http", "https"} for tab in command("tabs", {})):
            raise RuntimeError("Unexpected website in the fresh profile")
        while monotonic() < start + seconds:
            if log.exists() and log.stat().st_size > MAX_CAPTURE:
                raise RuntimeError("Startup capture exceeded its size limit")
            sleep(0.2)
        observed = round(monotonic() - start, 2)
        command("open", {"url": f"http://127.0.0.1:{server.server_port}{marker}"})
        if not received.wait(10):
            raise RuntimeError("Local control request did not reach the server")
    finally:
        try:
            if command:
                command("quit", {})
                wait_until(lambda: not executable_owners(app))
                assert_clean_native_exit(profile)
        finally:
            server.shutdown()
            server.server_close()
            subprocess.run(["defaults", "delete", suite], capture_output=True, check=False)
    return {"build": app.build, "engine": app.engine["chromiumVersion"],
            "frameworkSHA256": app.engine["frameworkSHA256"], "coldStartupSeconds": observed,
            "scope": "browser network service, fresh unauthenticated profile",
            "savedSearchEngine": search_engine,
            "keychainUIBlocked": True, "cleanNativeShutdownChecked": True,
            **summarize(log, marker)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--seconds", type=int, default=60)
    parser.add_argument('--google-search', action='store_true', help='start with Google selected in the disposable profile')
    args = parser.parse_args()
    if not 30 <= args.seconds <= 120:
        parser.error("--seconds must be between 30 and 120")
    app = inspect_app(args.app)
    if app.bundle != "app.taiga.browser.dev" or executable_owners(app):
        parser.error("Use a stopped signed TAIGA Development bundle")
    with TemporaryDirectory(prefix="taiga-startup-network-") as temporary:
        result = check(app, Path(temporary).resolve(), args.seconds, google_search=args.google_search)
    report = json.dumps(result, indent=2) + "\n"
    if args.report:
        with args.report.open("x", encoding="utf-8") as handle:
            handle.write(report)
    print(report, end="")
    return int(bool(result["externalBrowserRequestsBeforeControl"]))


if __name__ == "__main__":
    sys.exit(main())
