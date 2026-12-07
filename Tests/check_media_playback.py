"""Check first playback in a signed TAIGA Development build using synthetic local media."""
import argparse
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep
from urllib.parse import urlsplit
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from engine_manifest import FRAMEWORK
from update_platform import executable_owners, inspect_app, lsof_pids, running_owner
from check_webrtc import assert_clean_native_exit

CASES = (("h264", "click"), ("aac", "click"), ("webm", "click"),
         ("h264", "graph-first"), ("h264", "restored"))
TRACE_MARK = "TAIGA media test play"
TRACE_CUTOFF = "TAIGA media test verify signal"


class FixtureServer(BaseHTTPRequestHandler):
    def __init__(self, *args, files, **kwargs):
        self.files = files
        super().__init__(*args, **kwargs)

    def log_message(self, *_args):
        pass

    def do_GET(self):
        self.serve(send_body=True)

    def do_HEAD(self):
        self.serve(send_body=False)

    def serve(self, send_body):
        fixture = self.files.get(urlsplit(self.path).path)
        if not fixture:
            self.send_error(404)
            return
        mime, data = fixture
        first, last = 0, len(data) - 1
        requested_range = self.headers.get("Range")
        if requested_range:
            match = re.fullmatch(r"bytes=(\d*)-(\d*)", requested_range)
            if not match or not any(match.groups()):
                self.send_error(416)
                return
            if match[1]:
                first = int(match[1])
                last = min(last, int(match[2])) if match[2] else last
            else:
                first = max(0, len(data) - int(match[2]))
            if first > last:
                self.send_error(416)
                return
        self.send_response(206 if requested_range else 200)
        self.send_header("Content-Type", mime)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(last - first + 1))
        if requested_range:
            self.send_header("Content-Range", f"bytes {first}-{last}/{len(data)}")
        self.end_headers()
        if send_body:
            try:
                self.wfile.write(data[first:last + 1])
            except (BrokenPipeError, ConnectionResetError):
                pass


def media_fixtures(directory, ffmpeg):
    audio = ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000"]
    video = ["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30"]
    files = {"/": ("text/html; charset=utf-8", (Path(__file__).parent / "fixtures/media-playback.html").read_bytes())}
    encodings = [
        ("video.mp4", "video/mp4", video + audio, ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart"]),
        ("audio.m4a", "audio/mp4", audio, ["-c:a", "aac", "-movflags", "+faststart"]),
        ("video.webm", "video/webm", video + audio, ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-c:a", "libopus"]),
    ]
    for name, mime, inputs, encoding in encodings:
        path = directory / name
        subprocess.run([ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error",
                        *inputs, "-t", "7", *encoding, str(path)], check=True)
        files["/" + name] = (mime, path.read_bytes())
    return files


def wait_until(read, accept=bool, timeout=15):
    limit = monotonic() + timeout
    while monotonic() < limit:
        try:
            value = read()
            if accept(value):
                return value
        except RuntimeError:
            pass
        sleep(0.1)
    raise TimeoutError("Timed out waiting for the native fixture")


def audio_startup_trace(path):
    def read():
        try:
            return json.loads(path.read_text())["traceEvents"]
        except (OSError, ValueError, KeyError):
            return None

    events = wait_until(read, timeout=16)
    start = next((event["ts"] for event in events if event.get("name") == TRACE_MARK), None)
    if start is None:
        raise RuntimeError("Audio trace did not include the playback request")
    end = next((event["ts"] for event in events if event.get("name") == TRACE_CUTOFF), float("inf"))
    boundaries = {
        "rendererRequestedOutput": "AudioOutputDevice::Start",
        "outputStreamOpen": "OutputController::RecreateStream_Open",
        "outputStreamStarted": "OutputController::StartStream",
        "firstHardwareCallback": "AUHALStream::Render",
        "firstOutputCallback": "OutputController::OnMoreData",
        "firstRendererCallback": "AudioRendererImpl::Render",
    }
    names = set(boundaries.values())
    first = {}
    for event in events:
        if event.get("ph") not in ("B", "X", "I", "i") or not start <= event.get("ts", 0) < end:
            continue
        name = event.get("name")
        if name in names and (name not in first or event["ts"] < first[name]["ts"]):
            first[name] = event
    return {
        label: {"afterPlayMs": round((first[name]["ts"] - start) / 1000, 3),
                "durationMs": round(first[name]["dur"] / 1000, 3) if "dur" in first[name] else None}
        for label, name in boundaries.items() if name in first
    }


def first_playback(app, profile, url, codec, mode, result, audio_trace=False):
    suite = "app.taiga.qa.media." + uuid4().hex
    browser = None
    trace = profile / "startup-trace.json" if audio_trace else None
    recording = False

    def launch(record):
        if executable_owners(app):
            raise RuntimeError("Quit this Development bundle before running the check")
        command = ["open", "-n", "--env", f"TAIGA_DATA_DIR={profile}",
                   "--env", f"TAIGA_DEFAULTS_SUITE={suite}", "-a", str(app.path)]
        if record:
            command += ["--args", "--trace-startup=audio,media,blink.user_timing", "--trace-startup-duration=8",
                        "--trace-startup-format=json", f"--trace-startup-file={trace}"]
        subprocess.run(command, check=True)
        owner = wait_until(lambda: running_owner(app, profile))
        framework = (app.path / 'Contents/Frameworks' / FRAMEWORK).resolve(strict=True)
        if owner.pid not in lsof_pids('-Fp', str(framework)):
            owner.control.command('quit', {})
            wait_until(lambda: not executable_owners(app), timeout=25)
            raise RuntimeError('The native owner did not load the tested framework')
        return owner.control.command

    def stop():
        browser("quit", {})
        wait_until(lambda: not executable_owners(app), timeout=25)
        assert_clean_native_exit(profile)

    try:
        recording = audio_trace and mode != "restored"
        browser = launch(recording)
        tab = browser("open", {"url": url})["id"]

        def evaluate(expression):
            return browser("evaluate", {"tab": tab, "expression": expression})

        wait_until(lambda: evaluate("typeof window.probe === 'object' && !document.hidden"))
        if mode == "restored":
            stop()
            browser = None
            recording = audio_trace
            browser = launch(recording)
            if not any(row["id"] == tab and row["url"] == url and row["active"]
                       for row in browser("tabs", {})):
                raise RuntimeError("The original media tab did not restore")
            wait_until(lambda: evaluate("typeof window.probe === 'object' && !document.hidden"))
        browser("events", {"tab": tab, "start": True})
        browser("cdp", {"tab": tab, "method": "Media.enable"})
        browser("window", {"focus": True})
        def browser_focused():
            state = browser("geometry", {"diagnostics": True})
            root = next(window["number"] for window in state["nativeWindows"] if window["main"])
            return state["appActive"] and any(window["key"] and
                (window["main"] or window["ownedSurface"] and window["parent"] == root)
                for window in state["nativeWindows"]) and evaluate("!document.hidden")
        wait_until(browser_focused)
        result["beforePlayWindow"] = browser("geometry", {"diagnostics": True})
        if mode == "graph-first":
            evaluate("void probe.play(true); true")
        else:
            point = evaluate("(() => {const b=document.querySelector('button').getBoundingClientRect();return {x:b.x+b.width/2,y:b.y+b.height/2}})()")
            for event in ("mousePressed", "mouseReleased"):
                browser("cdp", {"tab": tab, "method": "Input.dispatchMouseEvent",
                                "params": {**point, "type": event, "button": "left", "clickCount": 1}})
        samples = []
        progress = result["startupProgress"] = {
            "firstBufferReadyMs": None, "firstAdvanceMs": None, "thresholdReachedMs": None,
            "visibleInAllSamples": True,
        }

        def read_startup():
            state = evaluate("probe.read()")
            samples.append({key: state[key] for key in (
                "elapsed", "time", "frames", "ready", "paused", "visible", "bufferedEnd", "networkState"
            )})
            if state.get("elapsed") is not None:
                elapsed = round(state["elapsed"], 1)
                progress["visibleInAllSamples"] &= state["visible"]
                if progress["firstBufferReadyMs"] is None and state["ready"] >= 3:
                    progress["firstBufferReadyMs"] = elapsed
                if state["visible"] and not state["paused"] and (codec == "aac" or state["frames"] > 0):
                    if progress["firstAdvanceMs"] is None and state["time"] >= 0.04:
                        progress["firstAdvanceMs"] = elapsed
                    if state["time"] >= 1.25:
                        progress["thresholdReachedMs"] = elapsed
            return state

        try:
            # Let the ordinary output clock advance before finish() attaches
            # Web Audio and changes the playback pipeline.
            wait_until(read_startup, lambda state: (
                state["time"] >= 1.25 and state["visible"] and not state["paused"]
                and (codec == "aac" or state["frames"] > 0)), timeout=4)
        except TimeoutError as timeout:
            result["startupSamples"] = samples[-32:]
            try:
                result["beforeCleanup"] = evaluate("probe.read()")
                result["mediaEvents"] = [entry for entry in browser("events", {"tab": tab})
                                         if entry["method"].startswith("Media.")]
            except RuntimeError as error:
                result["diagnosticError"] = str(error)
            if not progress["visibleInAllSamples"]:
                raise TimeoutError("The playback fixture lost visibility before startup was verified") from timeout
            raise TimeoutError("Media did not reach 1.25 seconds within the startup window") from timeout
        result.update(evaluate("probe.finish()"))
        result["passed"] = (result["audioRMS"] > 0.01 and (codec == "aac" or result["pixels"])
                            and result["seek"]["paused"] and not result["seek"]["seeking"]
                            and abs(result["seek"]["time"] - 3.5) < 0.05
                            and result["rate"] == 1.25 and result["finalTime"] >= 4)
        if not result["passed"]:
            raise RuntimeError(f"{codec}/{mode}: decoded signal, seek or speed check failed")
    finally:
        try:
            if browser and recording:
                try:
                    result["audioStartupTrace"] = audio_startup_trace(trace)
                except (OSError, RuntimeError) as error:
                    result["audioTraceError"] = str(error)
        finally:
            if browser:
                stop()
            subprocess.run(["defaults", "delete", suite], capture_output=True, check=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="path to the signed Development bundle")
    parser.add_argument("--report", type=Path, help="optional JSON evidence file")
    parser.add_argument("--case", choices=[f"{codec}-{mode}" for codec, mode in CASES],
                        help="run one named case")
    parser.add_argument("--audio-trace", action="store_true", help="capture timings from the isolated native audio process")
    arguments = parser.parse_args()
    app = inspect_app(arguments.app)
    if app.bundle != "app.taiga.browser.dev":
        parser.error("use a Development bundle")
    if executable_owners(app):
        parser.error("quit this Development bundle before running the check")
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        parser.error("ffmpeg is needed to generate local media fixtures")
    report = {"build": app.build, "framework": app.engine["frameworkSHA256"], "cases": {}}
    with TemporaryDirectory(prefix="taiga-media-check-") as temp:
        root = Path(temp)
        files = media_fixtures(root, ffmpeg)
        server = ThreadingHTTPServer(("127.0.0.1", 0), partial(FixtureServer, files=files))
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            for codec, mode in CASES:
                name = f"{codec}-{mode}"
                if arguments.case is not None and name != arguments.case:
                    continue
                result = report["cases"][name] = {}
                profile = root / name
                profile.mkdir(mode=0o700)
                try:
                    first_playback(app, profile, f"http://127.0.0.1:{server.server_port}/?codec={codec}",
                                   codec, mode, result, audio_trace=arguments.audio_trace)
                    if arguments.audio_trace and "audioStartupTrace" not in result:
                        raise RuntimeError(result["audioTraceError"])
                except Exception as error:
                    result["error"] = str(error)
                    raise
                print(f"PASS {name}", flush=True)
        finally:
            server.shutdown()
            server.server_close()
            if arguments.report:
                arguments.report.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
