"""Verify a history entry's removal in a disposable TAIGA profile."""

import argparse
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import sqlite3

from check_history_referrers import fixture
from check_webrtc import native_test_profile, wait_for
from taiga_update import write_json


def check(app):
    target = "https://history-removal-fixture.example.test/recording"
    neighbor = "https://history-removal-fixture.example.test/unrelated"
    epoch = datetime(1601, 1, 1, tzinfo=timezone.utc)
    midday = datetime.now().astimezone().replace(hour=12, minute=0, second=0, microsecond=0)
    older = (midday - timedelta(days=3) - epoch) // timedelta(microseconds=1)
    recent = (midday - timedelta(days=1) - epoch) // timedelta(microseconds=1)
    standalone_navigation = 0x30000001  # TYPED with CHAIN_START and CHAIN_END.
    visits = [(1, 1, older, 0, standalone_navigation, 50), (2, 1, recent, 0, standalone_navigation, 60),
              (3, 1, recent + 20_000_000, 0, standalone_navigation, 70),
              (4, 2, recent + 40_000_000, 0, standalone_navigation, 80)]
    pages = [(1, target, "Selected recording", 3, 0, visits[2][2], 0),
             (2, neighbor, "Unrelated recording", 1, 0, visits[3][2], 0)]
    prepared = []

    def prepare(profile):
        path = profile / "history-removal.sqlite"
        fixture(path, pages, visits)
        prepared.append(path)

    with native_test_profile(app, prepare_profile=prepare) as (command, restart):
        source = prepared[0]
        assert command("status", {})["profile"] == "agent"
        build = int(command("status", {})["build"])
        migrate = lambda operation, **fields: command("migration", {"operation": operation, **fields})
        preview = migrate("preview_history", path=str(source))
        job = migrate("import_history", previewID=preview["previewID"])

        def terminal():
            state = migrate("history_status", jobID=job["id"])
            return state["job"] if not state["running"] else None

        assert wait_for(terminal)["addedVisits"] == 4

        def search(query, **fields):
            return command("history", {"operation": "search", "query": query, "limit": 10, **fields})["items"]

        def timestamp(windows_time):
            return windows_time / 1000 - 11_644_473_600_000

        older_ms, recent_ms = timestamp(older), timestamp(recent)
        selected = search("Selected recording", since=recent_ms - 1)
        assert len(selected) == 1 and selected[0]["url"] == target
        assert selected[0]["lastVisitTime"] == timestamp(visits[2][2])
        try:
            response = command("history", {"operation": "remove", "removalID": selected[0]["removalID"]})
            confirmed = response["removed"] is True
        except RuntimeError:
            confirmed = False

        assert search("Selected recording", since=recent_ms - 1) == []
        remaining = search("Selected recording")
        assert len(remaining) == 1 and remaining[0]["lastVisitTime"] == older_ms
        assert [entry["url"] for entry in search("Unrelated recording")] == [neighbor]

        def cold_check():
            db = source.parent / "Chromium/agent/History"
            with sqlite3.connect(db.as_uri() + "?mode=ro", uri=True) as connection:
                result = connection.execute(
                    """SELECT u.url, v.visit_time, v.visit_duration
                       FROM visits v JOIN urls u ON u.id=v.url
                       WHERE u.url IN (?,?) ORDER BY v.visit_time""",
                    (target, neighbor),
                ).fetchall()
            assert result == [(target, older, 50), (neighbor, visits[3][2], 80)]

        restart(before_launch=cold_check)
        assert search("Selected recording")[0]["lastVisitTime"] == older_ms
        assert [entry["url"] for entry in search("Unrelated recording")] == [neighbor]

    return {"build": build, "removalConfirmed": confirmed, "selectedDayRemoved": True,
            "olderSameURLPreserved": True, "unrelatedSameDayPreserved": True,
            "coldSQLiteVerified": True, "cleanNativeExit": True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--expect-old-confirmation-error", action="store_true")
    args = parser.parse_args()
    proof = check(args.app)
    assert proof["removalConfirmed"] != args.expect_old_confirmation_error, proof
    if args.report:
        write_json(args.report, proof)
    print(json.dumps(proof))
