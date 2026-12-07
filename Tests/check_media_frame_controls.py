"""Check playback commands for a local video in a cross-site browser frame."""

import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
from threading import Thread

from check_media_playback import FixtureServer, media_fixtures, wait_until
from check_webrtc import native_test_profile


def exercise(command, server):
    port = server.server_port
    top = f"http://127.0.0.1:{port}/parent"
    child = f"http://localhost:{port}/player"
    command("settings", {"autoTranslate": False})
    tab = command("open", {"url": top})["id"]

    def protocol(method, params=None):
        return command("cdp", {"tab": tab, "method": method, "params": params or {}})

    def media(operation, **fields):
        return protocol("TAIGA.media", {"operation": operation, **fields})

    command("events", {"tab": tab, "start": True})
    child_target = wait_until(lambda: next((
        target["targetId"] for target in protocol("Target.getTargets")["targetInfos"]
        if target["type"] == "iframe" and target["url"] == child
    ), None))
    wait_until(lambda: any(row["id"] == tab and row["url"] == top and not row["loading"]
                           for row in command("tabs", {})))

    def players():
        return {item["title"]: item for item in media("list")
                if item["tab"] == tab and item["video"]}

    wait_until(lambda: "Direct recording" in players())
    listing = wait_until(players, lambda items: "Embedded recording" in items, timeout=6)
    original = listing["Direct recording"]
    embedded = listing["Embedded recording"]
    assert original["id"] != embedded["id"] and embedded["paused"]
    player_id = embedded["id"]
    current_sessions = {entry["params"]["sessionId"] for entry in command("events", {"tab": tab})
                        if entry["method"] == "Target.attachedToTarget"
                        and entry["params"]["targetInfo"]["targetId"] == child_target}
    assert current_sessions, "Expected the media panel to attach to the frame"
    replacement_session = protocol("Target.attachToTarget", {"targetId": child_target, "flatten": True})["sessionId"]
    for session in current_sessions - {replacement_session}:
        protocol("Target.detachFromTarget", {"sessionId": session})
    rebound = wait_until(lambda: players().get("Embedded recording"))
    assert rebound["id"] == player_id, "The same player must survive a change of inspector session"
    assert not media("play", mediaID=player_id)["paused"]
    advancing = wait_until(lambda: players().get("Embedded recording"),
                           lambda item: item and item["currentTime"] >= .25)
    assert players()["Direct recording"]["paused"], "Playing in the frame also started the outer video"
    assert advancing["id"] == player_id, "The embedded player's ID changed during ordinary playback"
    stopped = media("pause", mediaID=player_id)
    assert stopped["paused"]
    seek = media("seek", mediaID=player_id, value=2)
    assert abs(seek["currentTime"] - stopped["currentTime"] - 2) < .1
    assert media("rate", mediaID=player_id, value=1.25)["rate"] == 1.25

    command("evaluate", {"tab": tab, "expression":
                          "document.querySelector('iframe').src += '?replacement'; true"})
    replacement = wait_until(lambda: players().get("Embedded recording"),
                             lambda item: item and item["id"] != player_id)
    assert replacement["paused"] and replacement["rate"] == 1
    try:
        media("play", mediaID=player_id)
    except RuntimeError:
        assert players()["Embedded recording"]["paused"]
    else:
        raise AssertionError("An expired frame control acted on the replacement video")

    return {"build": int(command("status", {})["build"]), "crossSiteTarget": True,
            "embeddedPlaybackPauseSeekRate": True, "samePlayerIDWhilePlaying": True,
            "samePlayerIDAfterReattach": True, "directPlayerUntouched": True, "expiredIDRejected": True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        parser.error("ffmpeg is required to generate a local video")
    with TemporaryDirectory(prefix="taiga-media-frames-") as temporary:
        files = media_fixtures(Path(temporary), ffmpeg)
        handler = partial(FixtureServer, files=files)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            child = f"http://localhost:{server.server_port}/player"
            files["/parent"] = ("text/html; charset=utf-8", (
                '<!doctype html><video muted preload="auto" aria-label="Direct recording" src="/video.mp4"></video>'
                f'<iframe src="{child}" width="420" height="260"></iframe>'
            ).encode())
            files["/player"] = ("text/html; charset=utf-8", (
                '<!doctype html><video muted preload="auto" controls aria-label="Embedded recording" src="/video.mp4"></video>'
            ).encode())
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                with native_test_profile(args.app, foreground=True) as (command, _):
                    report = exercise(command, server)
            finally:
                server.shutdown()
    report["cleanNativeExit"] = True
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
