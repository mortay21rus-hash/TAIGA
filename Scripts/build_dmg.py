#!/usr/bin/env python3
"""Package a signed TAIGA release with the native offline macOS installer."""
import argparse
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
from tempfile import TemporaryDirectory

from check_build_output import APP_FOLDERS
from signing_identity import setup
from update_platform import inspect_app

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    subprocess.run(args, check=True)


@contextmanager
def signer():
    directory = Path(os.environ["TAIGA_SIGNING_DIR"])
    if not (directory / "identity.p12").is_file():
        raise RuntimeError("Use the existing signing identity for this release")
    identity = setup(directory)
    try:
        yield ["/usr/bin/codesign", "--force", "--timestamp=none", "--keychain",
               identity["keychain"], "--sign", identity["identity"]]
    finally:
        run("/usr/bin/security", "lock-keychain", identity["keychain"])


def verify(path):
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", path)


def build_image(app, output, sources):
    name = APP_FOLDERS[app.bundle]
    if app.path.name != name + ".app" or app.engine.get("verified") is not True:
        raise RuntimeError("Expected a verified release with its canonical app name")
    metadata = plistlib.loads((app.path / "Contents/Info.plist").read_bytes())
    if metadata.get("TAIGASupportFolder") != name:
        raise RuntimeError("Unexpected storage directory")
    if output.suffix != ".dmg" or output.is_symlink() or app.path in output.resolve().parents:
        raise RuntimeError("Choose a separate .dmg output file")
    run("/usr/bin/lipo", app.executable, "-verify_arch", "arm64")
    with TemporaryDirectory(prefix="dmg-", dir=os.environ["TAIGA_WORK_DIR"]) as directory:
        work = Path(directory)
        volume = work / "volume"
        installer = volume / f"Установить {name}.app"
        resources = installer / "Contents/Resources"
        resources.mkdir(parents=True)
        executable = installer / "Contents/MacOS/Installer"
        executable.parent.mkdir()
        info = dict(CFBundleName=f"{name} Installer", CFBundleExecutable=executable.name,
                    CFBundleIdentifier=app.bundle + ".installer", CFBundlePackageType="APPL",
                    CFBundleShortVersionString=metadata["CFBundleShortVersionString"],
                    CFBundleVersion=str(app.build), CFBundleIconFile="AppIcon",
                    LSMinimumSystemVersion="26.0", NSHighResolutionCapable=True,
                    CFBundleDevelopmentRegion="ru", CFBundleLocalizations=["ru", "en"],
                    TAIGAProduct=app.bundle, TAIGACDHash=app.digest)
        (installer / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        for lang, title in [("ru", f"Установить {name}"), ("en", f"Install {name}")]:
            folder = resources / (lang + ".lproj")
            folder.mkdir()
            (folder / "InfoPlist.strings").write_text(f'"CFBundleDisplayName" = "{title}";\n')
        icon = app.path / "Contents/Resources/AppIcon.icns"
        shutil.copyfile(icon, resources / icon.name)
        shutil.copyfile(icon, volume / ".VolumeIcon.icns")
        run("/usr/bin/SetFile", "-a", "C", volume)
        run("/usr/bin/xcrun", "swiftc", "-target", "arm64-apple-macos26.0", "-swift-version", "6",
            "-O", "-parse-as-library", *sources, "-o", executable)
        # Keep the browser out of Launch Services until it has been installed.
        run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", app.path, resources / "Browser.zip")
        if inspect_app(app.path) != app:
            raise RuntimeError("Browser changed during packaging")
        image = work / "install.dmg"
        with signer() as sign:
            run("/usr/bin/codesign", "--verify", f"-R=certificate leaf = H\"{sign[-1]}\"", app.path)
            run(*sign, installer)
            verify(installer)
            run("/usr/bin/hdiutil", "create", "-quiet", "-volname", f"{name} {app.build}",
                "-fs", "HFS+", "-format", "UDZO", "-srcfolder", volume, image)
            run(*sign, "--identifier", app.bundle + ".dmg", image)
        run("/usr/bin/hdiutil", "verify", "-quiet", image)
        verify(image)
        with image.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        checksum = work / "install.sha256"
        checksum.write_text(f"{digest}  {output.name}\n")
        os.replace(image, output)
        os.replace(checksum, output.with_suffix(".dmg.sha256"))
        print(f"{name} {app.build}  {digest}  {output}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    app = inspect_app(args.app)
    if app.bundle not in ("app.taiga.browser", "app.taiga.browser.agent"):
        parser.error("Choose a signed TAIGA or TAIGA Agent release")
    build_image(app, args.output, sorted((ROOT / "Installer").glob("*.swift")))


if __name__ == "__main__":
    main()
