"""Native protocol, incremental referrers and cold persistence in an owned profile."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import sqlite3
from uuid import uuid4

from check_webrtc import native_test_profile, wait_for
from taiga_update import write_json


def fixture(path, pages, visits):
    connection = sqlite3.connect(path)
    try:
        connection.executescript('''
          CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT,visit_count INTEGER,
                            typed_count INTEGER,last_visit_time INTEGER,hidden INTEGER);
          CREATE TABLE visits(id INTEGER PRIMARY KEY,url INTEGER,visit_time INTEGER,
                              from_visit INTEGER,transition INTEGER,visit_duration INTEGER);
        ''')
        connection.executemany('INSERT INTO urls VALUES(?,?,?,?,?,?,?)', pages)
        connection.executemany('INSERT INTO visits VALUES(?,?,?,?,?,?)', visits)
        connection.commit()
    finally:
        connection.close()


def check(app):
    profiles = []
    proof = {'complete': False, 'personalProfilesTouched': False, 'cases': {}}
    now = datetime.now(timezone.utc) - datetime(1601, 1, 1, tzinfo=timezone.utc)
    stamp = (now.days * 86400 + now.seconds - 3600) * 1_000_000 + now.microseconds
    prefix = 'https://' + uuid4().hex + '.example.test/'
    parent, child, other = [prefix + suffix for suffix in ['parent', 'child', 'other']]
    pages = [(100, parent, 'Parent', 1, 0, stamp, 0),
             (101, child, 'Child', 1, 0, stamp + 123, 0),
             (102, other, 'Other', 1, 0, stamp - 123, 0)]
    visits = [(10, 100, stamp, 0, 0, 11), (11, 101, stamp + 123, 10, 0, 52),
              (12, 102, stamp - 123, 0, 0, 7)]

    def prepare(profile):
        profiles.append(profile)
        fixture(profile / 'partial.sqlite', pages[1:2], visits[1:2])
        fixture(profile / 'full.sqlite', pages[:2], visits[:2])
        conflict = [visits[0], (*visits[1][:3], 12, *visits[1][4:]), visits[2]]
        fixture(profile / 'conflict.sqlite', pages, conflict)

    with native_test_profile(app, prepare_profile=prepare) as (command, restart):
        profile = profiles[0]
        proof['build'] = command('status', {})['build']

        def import_file(name):
            preview = command('migration', {'operation': 'preview_history', 'path': str(profile / name)})
            job = command('migration', {'operation': 'import_history', 'previewID': preview['previewID']})
            def terminal():
                state = command('migration', {'operation': 'history_status', 'jobID': job['id']})
                return state if not state['running'] else None
            result = wait_for(terminal)['job']
            assert result['status'] == 'succeeded', 'Native history job did not commit'
            return result['addedVisits']

        def cold_links(expected_count):
            path = profile / 'Chromium/agent/History'
            connection = sqlite3.connect(path.as_uri() + '?mode=ro', uri=True)
            try:
                connection.execute('PRAGMA query_only=ON')
                rows = connection.execute('''SELECT u.url,v.id,v.from_visit,v.visit_time,v.visit_duration
                    FROM visits v JOIN urls u ON u.id=v.url WHERE u.url IN (?,?,?)''',
                    (parent, child, other)).fetchall()
            finally:
                connection.close()
            assert len(rows) == expected_count
            by_url = {row[0]: row[1:] for row in rows}
            assert by_url[child][1] == by_url[parent][0], 'Missing native referrer after cold restart'
            assert by_url[child][2:] == (stamp + 123, 52), 'Visit timestamp/duration changed'

        assert import_file('partial.sqlite') == 1
        assert import_file('full.sqlite') == 1
        assert import_file('full.sqlite') == 0
        restart(before_launch=lambda: cold_links(2))
        proof['cases']['restoredLaterParentAndIdempotency'] = True
        assert import_file('conflict.sqlite') == 1
        assert import_file('conflict.sqlite') == 0
        restart(before_launch=lambda: cold_links(3))
        proof['cases']['existingNonzeroReferrerAndVisitFieldsPreserved'] = True
        proof['keychainUIBlocked'] = command('geometry', {})['keychainUIBlocked']
    proof.update(complete=True, ownedProfileRemoved=True, cleanNativeExit=True)
    return proof


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    proof = check(args.app)
    write_json(args.report, proof)
    print(json.dumps(proof))
