"""Mount two signed images and exercise installation with a disposable MacBook-only profile."""
import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import uuid

from check_webrtc import wait_for, assert_clean_native_exit
from check_extension_storage_merge import package
from build_dmg import build_image, signer, verify, run
from update_platform import inspect_app, executable_owners, running_owner, live_state

ROOT = Path(__file__).resolve().parents[1]
DEV = "TAIGA Development.app"


def images(source, work):
    release = inspect_app(source)
    assert release.bundle == "app.taiga.browser" and release.build > 1
    app = work / DEV
    sources = [ROOT / "Installer" / f for f in ("Browser.swift", "Installation.swift", "Release.swift")]
    sources.append(ROOT / "Tests/fixtures/InstallerProbe.swift")
    run("/bin/cp", "-cR", source, app)
    info = app / "Contents/Info.plist"
    data = plistlib.loads(info.read_bytes())
    for key in ("CFBundleURLTypes", "CFBundleDocumentTypes"):
        data.pop(key, None)
    data.update(CFBundleIdentifier="app.taiga.browser.dev", TAIGASupportFolder=DEV[:-4],
                CFBundleDisplayName=DEV[:-4])
    for offset, label in ((-1, "before"), (0, "after")):
        data["CFBundleVersion"] = str(release.build + offset)
        info.write_bytes(plistlib.dumps(data))
        with signer() as sign:
            run(*sign, app)
        build_image(inspect_app(app), work / f"{label}.dmg", sources)
    assert not executable_owners(inspect_app(app))
    shutil.rmtree(app)


@contextmanager
def mounted(image):
    mount = image.with_suffix(".volume")
    mount.mkdir()
    run("hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-quiet", "-mountpoint", mount, image)
    try:
        installer, = mount.glob("*.app")
        verify(installer)
        yield installer / "Contents/MacOS/Installer"
    finally:
        run("hdiutil", "detach", "-quiet", mount)
        mount.rmdir()


def launch(app, profile, suite, probe):
    x, y, w, h = map(float, subprocess.check_output([probe, "screen"], text=True).split())
    assert w >= 1000 and h >= 700 and app.bundle == "app.taiga.browser.dev"
    assert not executable_owners(app)
    run("/usr/bin/open", "-gjn", "--env", f"TAIGA_DATA_DIR={profile}", "--env",
        f"TAIGA_DEFAULTS_SUITE={suite}", "-a", app.path)
    owner = wait_for(lambda: running_owner(app, profile))
    command = owner.control.command
    command("window", dict(x=x+24, y=y+22, width=w-48, height=h-44))
    command("window", {"focus": True})
    wait_for(lambda: command("extensions", {})["available"])
    return owner


def exercise(root, probe, before, after, port, cold):
    app_path = root / DEV
    profile = root / "profile"
    suite = "app.taiga.qa.dmg." + uuid.uuid4().hex

    def install(binary, success=True):
        result = subprocess.run([binary, root, suite], text=True, capture_output=True, timeout=100)
        print(result.stdout.strip(), flush=True)
        assert (result.returncode == 0) == success, result.stderr[-500:]
        return result.stdout.strip()

    def check_marker(app):
        service = json.loads((profile / "storage-version.json").read_bytes())["service"]
        assert service == f"TAIGA {app.bundle} Storage v2 {app.digest}"
        assert not (root / ".taiga-dmg-app.taiga.browser.dev").exists()

    install(before)
    assert install(before) == "current"
    first = inspect_app(app_path)
    assert first.bundle == "app.taiga.browser.dev"
    print("PASS fresh install and same-build reopen", flush=True)
    with (profile / ".update.lock").open("rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        install(after, success=False)
    assert inspect_app(app_path) == first
    print("PASS competing updater rejected", flush=True)
    owner = None
    try:
        owner = launch(first, profile, suite, probe)
        command = owner.control.command
        check_marker(first)
        command("settings", {"autoTranslate": False, "theme": "dark"})
        tab = command("open", {"url": f"http://127.0.0.1:{port}/"})["id"]
        page = lambda script: command("evaluate", {"tab": tab, "expression": script})
        cdp = lambda method, **params: command("cdp", {"tab": tab, "method": method, "params": params})
        wait_for(lambda: page("globalThis.documentIdentity"))
        command("tabs", {"operation": "pin", "tab": tab, "pinned": True})
        ext = root / "extension"
        identifier = package(ext)
        assert cdp("Extensions.loadUnpacked", path=str(ext))["id"] == identifier
        wait_for(lambda: identifier in {e["id"] for e in command("extensions", {})["extensions"]})
        page("document.cookie='imageProbe=check488; Max-Age=86400; Path=/';true")
        assert page("document.cookie.includes('imageProbe=check488')")
        snap = cdp("TAIGA.elements", operation="list", name="Draft")
        field = next(e for e in snap["elements"] if e["name"] == "Draft")
        cdp("TAIGA.elements", operation="fill", snapshot=snap["snapshot"], ref=field["ref"], text="test draft")
        assert page("navigator.userActivation.hasBeenActive")
        cdp("Page.disable")
        install(after, success=False)
        dialog = wait_for(lambda: (d := cdp("TAIGA.beforeUnload"))["open"] and d["ready"] and d)
        assert cdp("TAIGA.beforeUnload", operation="respond", dialogID=dialog["dialogID"], accept=False)["requested"]
        wait_for(lambda: not cdp("TAIGA.beforeUnload")["open"])
        assert page("document.getElementById('draft').value") == "test draft"
        page("onbeforeunload=null;true")
        assert inspect_app(app_path) == first
        check_marker(first)
        print("PASS unsaved document and old storage owner retained on cancellation", flush=True)
        previous = live_state(owner, include_tabs=True)
        if cold:
            command("quit", {})
            wait_for(lambda: not executable_owners(first))
            check_marker(first)
            # Simulate the interruption window after the signed handoff above,
            # before exchanging the bundles. Only the fixture profile is used.
            digest = plistlib.loads((after.parents[1] / "Info.plist").read_bytes())["TAIGACDHash"]
            stage = root / ".taiga-dmg-app.taiga.browser.dev"
            stage.mkdir(mode=0o700)
            (stage / "transaction.json").write_text(json.dumps({
                "path": str(app_path), "before": first.digest, "after": digest}))
            (profile / "storage-version.json").write_text(json.dumps({
                "service": f"TAIGA {first.bundle} Storage v2 {digest}"}))
        install(after)
        second = inspect_app(app_path)
        assert second.build == first.build + 1 and second.digest != first.digest
        check_marker(second)
        assert not executable_owners(second)
        install(before, success=False)
        assert inspect_app(app_path) == second
        check_marker(second)
        print("PASS", "interrupted and closed" if cold else "running", "browser update and downgrade protection", flush=True)
        owner = launch(second, profile, suite, probe)
        command = owner.control.command
        current = live_state(owner, include_tabs=True)
        for key in previous:
            assert previous[key] == current[key], f"Changed {key}"
        wait_for(lambda: page("globalThis.documentIdentity"))
        assert page("document.cookie.includes('imageProbe=check488')")
        page("onbeforeunload=null;true")
        check_marker(second)
        print(f"PASS {len(current['tabs'])} tabs, selection, pins, settings, bookmarks, mini-apps, "
              f"{len(current['extensions'])} extensions and persistent encrypted cookie", flush=True)
    finally:
        try:
            if app_path.exists():
                app = inspect_app(app_path)
                if executable_owners(app):
                    current_owner = running_owner(app, profile)
                    command = current_owner.control.command
                    modal = command("cdp", {"method": "TAIGA.beforeUnload", "params": {}})
                    if modal["open"]:
                        command("cdp", {"method": "TAIGA.beforeUnload", "params": {
                            "operation": "respond", "dialogID": modal["dialogID"], "accept": True}})
                    if "tab" in locals() and executable_owners(app):
                        try:
                            page("onbeforeunload=null;true")
                        except (RuntimeError, OSError):
                            pass
                    if executable_owners(app):
                        command("quit", {})
                    wait_for(lambda: not executable_owners(app))
                assert_clean_native_exit(profile)
        finally:
            subprocess.run(["defaults", "delete", suite], capture_output=True)
            pref = Path.home() / "Library/Preferences" / f"{suite}.plist"
            if pref.is_file() and not pref.is_symlink() and plistlib.loads(pref.read_bytes()) == {}:
                pref.unlink()


def verify_images(work, probe):
    from check_before_unload import Fixture, ThreadingHTTPServer, Thread
    with mounted(work / "before.dmg") as before, mounted(work / "after.dmg") as after:
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                for cold in (False, True):
                    root = Path(tempfile.mkdtemp(dir=work, prefix="taiga-dmg-test-"))
                    try:
                        exercise(root, probe, before, after, server.server_port, cold)
                    finally:
                        if not (root / DEV).exists() or not executable_owners(inspect_app(root / DEV)):
                            shutil.rmtree(root)
            finally:
                server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    work = Path(tempfile.mkdtemp(dir=os.environ["TAIGA_WORK_DIR"], prefix="dmg-check-"))
    try:
        probe = work / "screen"
        run("xcrun", "swiftc", ROOT / "Tests/fixtures/StartInteraction.swift", "-o", probe)
        run(probe, "screen")
        images(args.app.resolve(), work)
        verify_images(work, probe)
    finally:
        if not any(work.glob("taiga-dmg-test-*")) and not any(work.glob("*.volume")):
            shutil.rmtree(work)
