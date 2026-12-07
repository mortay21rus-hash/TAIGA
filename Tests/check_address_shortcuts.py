"""Exercise the saved address suggestions used by the native address field."""

import argparse
import json
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory

from check_webrtc import native_test_profile, wait_for


def create_source(path):
    with sqlite3.connect(path) as database:
        database.execute("""
          CREATE TABLE omni_box_shortcuts (
            id TEXT PRIMARY KEY, text TEXT, url TEXT, description TEXT,
            contents TEXT, last_access_time INTEGER, number_of_hits INTEGER
          )
        """)
        database.executemany("INSERT INTO omni_box_shortcuts VALUES (?,?,?,?,?,?,?)", [
            ("1", "ПАЛИТРА", "https://example.test/one", "Шаблоны", "", 13380000000000001, 3),
            ("2", "Палитра цветов", "https://example.test/two", "Настройки", "", 13380000000000002, 20),
            ("3", "палитра", "https://example.test/one", "Дубликат", "", 13380000000000000, 2),
            ("4", "файл", "file:///tmp/owned.txt", "Локальный файл", "", 13380000000000003, 10),
            ("5", "настройки", "chrome://settings/search", "Настройки браузера", "", 13380000000000004, 4),
            ("6", "недопустимо", "javascript:1", "Не открывать", "", 13380000000000005, 1),
        ])


def exercise(app, source):
    paths = []
    with native_test_profile(app, prepare_profile=paths.append) as (command, restart):
        def shortcuts(operation, **fields):
            return command("cdp", {"method": "TAIGA.addressShortcuts", "params": {"operation": operation, **fields}})

        args = {"profile": "agent", "source": str(source)}
        result = shortcuts("import", **args)
        assert result == {"added": 4, "count": 4, "skipped": 2}, result
        assert shortcuts("import", **args)["added"] == 0
        expected = [
            {"url": "https://example.test/one", "title": "Шаблоны"},
            {"url": "https://example.test/two", "title": "Настройки"},
        ]
        assert shortcuts("matches", query="палитра")["items"] == expected
        assert shortcuts("matches", query="ПАЛИТ")["items"] == expected[::-1]
        assert shortcuts("matches", query="файл")["items"][0]["url"] == "file:///tmp/owned.txt"
        assert shortcuts("matches", query="настройки")["items"][0]["url"] == "taiga://settings/search"
        assert shortcuts("matches", query="")["items"] == []
        store = paths[0] / "address-shortcuts-agent.json"
        assert store.stat().st_mode & 0o777 == 0o600

        private = command("private_windows", {"operation": "open"})
        try:
            reply = command("private_windows", {"operation": "command", "id": private["id"], "command": {
                "action": "cdp", "method": "TAIGA.addressShortcuts",
                "params": {"operation": "matches", "query": "палитра"},
            }})
            assert reply["items"] == [], reply
        finally:
            command("private_windows", {"operation": "close", "id": private["id"]})

        command("profile", {"profile": "work"})
        wait_for(lambda: command("status", {})["profile"] == "work" and command("extensions", {})["available"])
        assert shortcuts("status") == {"profile": "work", "count": 0}
        command("profile", {"profile": "agent"})
        wait_for(lambda: command("status", {})["profile"] == "agent" and command("extensions", {})["available"])
        assert shortcuts("matches", query="палитра")["items"] == expected
        restart()
        assert shortcuts("matches", query="палитра")["items"] == expected
        shortcuts("clear", profile="agent")
        assert shortcuts("matches", query="палитра")["items"] == []
        assert json.loads(store.read_text()) == []
        return {"build": command("status", {})["build"], "added": result["added"], "skipped": result["skipped"],
                "matchedCyrillicAndExactInput": True, "persistedAcrossColdRestart": True,
                "privateAndOtherProfilesIsolated": True, "clearRemovedAllImportedRows": True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="taiga-address-shortcuts-") as directory:
        source = Path(directory) / "Shortcuts"
        create_source(source)
        report = exercise(args.app, source)
    print(json.dumps(report))
