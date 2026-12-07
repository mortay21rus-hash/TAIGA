"""Import exact local bookmark icons and retain them across a native restart."""

import argparse
import base64
import json
from pathlib import Path
import sqlite3
import struct
from tempfile import TemporaryDirectory
import zlib

from check_webrtc import native_test_profile


def png(red, green, blue):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", 32, 32, 8, 2, 0, 0, 0)
    row = b"\0" + bytes((red, green, blue)) * 32
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(row * 32)) + chunk(b"IEND", b"")


def make_cache(path, images):
    with sqlite3.connect(path) as database:
        database.executescript(
            """CREATE TABLE icon_mapping(page_url TEXT, icon_id INTEGER);
               CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER,
                 width INTEGER, height INTEGER, last_updated INTEGER, image_data BLOB);"""
        )
        for key, (url, image) in enumerate(images.items(), 1):
            database.execute("INSERT INTO icon_mapping VALUES (?,?)", (url, key))
            database.execute("INSERT INTO favicon_bitmaps VALUES (?,?,32,32,1,?)", (key, key, image))


def check(app, temporary):
    source = temporary / "Favicons"
    address = "https://icons.test/exact"
    missing = "https://icons.test/other"
    make_cache(source, {address: png(230, 20, 80), "https://icons.test/unbookmarked": png(30, 40, 250)})
    original = source.read_bytes()
    data = None

    def remember(profile):
        nonlocal data
        data = profile

    with native_test_profile(app, prepare_profile=remember, foreground=True) as (command, restart):
        command("bookmarks", {"operation":"add","title":"Owned favorite","url":address})
        command("bookmarks", {"operation":"add","title":"No matching icon","url":missing})
        baseline = command("bookmarks", {"operation":"library"})
        request = {"operation":"import_favicons","path":str(source),"profile":"agent"}
        try:
            command("bookmarks", {**request, "profile":"work"})
        except RuntimeError:
            pass
        else:
            raise AssertionError("The icon import accepted another profile")
        first = command("bookmarks",request)
        assert first["added"] == 1 and first["available"] == 1
        assert command("bookmarks",{"operation":"library"}) == baseline
        stored = data / "bookmark-favicons-agent.json"
        entries = json.loads(stored.read_bytes())
        assert set(entries) == {address}
        icon = base64.b64decode(entries[address],validate=True)
        assert icon.startswith(b"\x89PNG\r\n\x1a\n") and len(icon) <= 65_536
        assert source.read_bytes() == original

        native_profile = temporary / "source-profile"
        native_profile.mkdir()
        imported_address = "https://second.test/native-import"
        document = native_profile / "Bookmarks"
        document.write_text(json.dumps({"roots":{"bookmark_bar":{
            "type":"folder","name":"Owned folder","guid":"e6e23f66-9a5b-490d-8251-1818309ff330",
            "children":[{"type":"url","name":"Owned imported bookmark","url":imported_address,
                         "guid":"56786f76-fc3c-4d6c-8bdb-4a2d59ed1e0b"}]
        }}}))
        make_cache(native_profile/"Favicons", {imported_address:png(66, 220, 80)})
        preview = command("bookmarks", {"operation":"preview_import", "path":str(document)})
        assert preview["favicons"] == 1 and preview["added"] == 1
        assert stored.read_bytes() and json.loads(stored.read_bytes()) == entries
        command("bookmarks", {"operation":"import", "previewID":preview["previewID"]})
        after = command("bookmarks", {"operation":"library"})
        assert after["bookmarks"][:-1] == baseline["bookmarks"] and after["bookmarks"][-1]["url"] == imported_address
        after_icons = json.loads(stored.read_bytes())
        assert set(after_icons) == {address, imported_address} and after_icons[address] == entries[address]
        before = stored.read_bytes()
        restart()
        again = command("bookmarks",request)
        assert again["added"] == 0 and again["available"] == 2
        assert stored.read_bytes() == before and command("bookmarks",{"operation":"library"}) == after
        assert not (data / "bookmark-favicons-personal.json").exists()
    return {"imported":1,"exactURLOnly":True,"bookmarkFieldsAndOrderExact":True,
            "sourceDatabaseExact":True,"coldImportIsIdempotent":True,
            "normalImportReadSiblingCache":True,"differentProfileRejected":True,"cleanNativeExit":True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path)
    parser.add_argument("--report",type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="taiga-bookmark-favicons-") as temporary:
        result = check(args.app,Path(temporary))
    if args.report:
        args.report.write_text(json.dumps(result,indent=2)+"\n")
    print(json.dumps(result),flush=True)
