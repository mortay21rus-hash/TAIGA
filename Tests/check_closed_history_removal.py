"""Remove one recently closed entry while preserving the rest of its profile."""

import argparse
import json
from pathlib import Path
from uuid import uuid4

from check_webrtc import native_test_profile


def check(app):
    url = "https://closed-history-fixture.example.test/recording"
    entries = [
        {"id": str(uuid4()), "url": url, "title": title, "pinned": pinned}
        for title, pinned in (("Earlier copy", False), ("Selected entry", True), ("Later copy", False))
    ]
    target_id = entries[1]["id"]
    agent = {"tabs": entries, "importedIDs": [target_id]}
    personal = json.dumps({"tabs": [entries[1]], "importedIDs": []}).encode()
    expected = {"tabs": [entries[0], entries[2]], "importedIDs": [target_id]}
    prepared = []

    def prepare(directory):
        prepared.append(directory)
        (directory / "closed-tabs-agent.json").write_text(json.dumps(agent))
        (directory / "closed-tabs-personal.json").write_bytes(personal)

    with native_test_profile(app, prepare_profile=prepare) as (command, restart):
        build = int(command("status", {})["build"])
        original_tabs = command("tabs", {})
        original_closed = command("history", {"operation": "closed"})
        assert original_closed["profile"] == "agent"
        assert original_closed["items"] == list(reversed(entries))

        def remove(entry_id, profile):
            return command("cdp", {"method": "TAIGA.history", "params": {
                "operation": "remove_closed", "id": entry_id, "profile": profile,
            }})

        def rejected(entry_id, profile):
            try:
                remove(entry_id, profile)
            except RuntimeError as error:
                assert "Неизвестное действие истории" not in str(error), str(error)
                return
            raise AssertionError("Removal accepted an unrelated profile or entry")

        rejected(target_id, "personal")
        rejected(str(uuid4()), "agent")
        assert command("history", {"operation": "closed"}) == original_closed
        assert remove(target_id, "agent")["removed"] is True
        assert command("history", {"operation": "closed"})["items"] == list(reversed(expected["tabs"]))
        assert command("tabs", {}) == original_tabs

        def check_on_disk():
            directory = prepared[0]
            assert json.loads((directory / "closed-tabs-agent.json").read_text()) == expected
            assert (directory / "closed-tabs-personal.json").read_bytes() == personal

        restart(before_launch=check_on_disk)
        assert command("history", {"operation": "closed"})["items"] == list(reversed(expected["tabs"]))
        rejected(target_id, "agent")
        assert command("tabs", {}) == original_tabs

    return {"build": build, "sameURLCopiesPreserved": True, "otherProfileExact": True,
            "importIdentityPreserved": True, "staleRemovalRejected": True,
            "persistedAfterRestart": True, "openTabsExact": True, "cleanNativeExit": True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    proof = check(args.app)
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + "\n")
    print(json.dumps(proof))
