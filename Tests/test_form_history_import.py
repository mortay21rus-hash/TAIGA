from contextlib import closing
from pathlib import Path
import sqlite3
import sys
import tempfile
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from taiga_update import exclusive
from import_form_history import merge_form_history, profile_database


class FormHistoryImportTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.source = self.root / 'source' / 'Web Data'
        self.destination = self.root / 'Chromium' / 'Default' / 'Web Data'
        self.root.chmod(0o755)
        self.now = int(time.time())
        for path in (self.source, self.destination):
            path.parent.mkdir(mode=0o700, parents=True)
            with closing(sqlite3.connect(path)) as db, db:
                db.executescript("""
                    CREATE TABLE autofill (
                        name VARCHAR, value VARCHAR, value_lower VARCHAR,
                        date_created INTEGER DEFAULT 0, date_last_used INTEGER DEFAULT 0,
                        count INTEGER DEFAULT 1, PRIMARY KEY (name, value)
                    );
                    CREATE TABLE unrelated (value TEXT);
                """)
                db.execute("INSERT INTO unrelated VALUES ('local marker')")
        (self.root / '.instance.lock').touch(mode=0o600)

    def insert(self, path, name, value, *, age=0, count=1):
        timestamp = self.now - age
        with closing(sqlite3.connect(path)) as db, db:
            db.execute('INSERT INTO autofill VALUES (?, ?, ?, ?, ?, ?)',
                       (name, value, value.lower(), timestamp - 10, timestamp, count))

    def read(self, path):
        with closing(sqlite3.connect(path)) as db:
            return db.execute('SELECT * FROM autofill ORDER BY name, value').fetchall()

    def test_merge_preserves_native_rows_and_original_metadata(self):
        self.insert(self.source, 'catalog_query', 'Лесная мозаика', age=300, count=3)
        self.insert(self.source, 'duplicate', 'existing', age=200, count=9)
        self.insert(self.destination, 'duplicate', 'existing', count=2)
        self.insert(self.destination, 'own', 'existing local suggestion')
        before = self.read(self.destination)
        source_bytes = self.source.read_bytes()
        preview = merge_form_history(self.source, self.destination, apply=False, now=self.now)
        self.assertEqual(preview, {'eligible': 2, 'added': 1, 'kept': 1, 'skipped': 0})
        self.assertEqual(self.read(self.destination), before)
        self.assertEqual(merge_form_history(self.source, self.destination, apply=True, now=self.now), preview)
        self.assertEqual(self.read(self.destination), sorted([*before, self.read(self.source)[0]]))
        repeat = merge_form_history(self.source, self.destination, apply=True, now=self.now)
        self.assertEqual(repeat['added'], 0)
        self.assertEqual(self.source.read_bytes(), source_bytes)

    def test_credentials_and_expired_suggestions_do_not_import(self):
        for name in ('currentPassword', 'access_token', 'otp', 'card-number', 'пароль'):
            self.insert(self.source, name, 'fixture')
        self.insert(self.source, 'old', 'expired', age=435 * 86400)
        self.insert(self.source, 'ordinary', 'fixture')
        result = merge_form_history(self.source, self.destination, apply=True, now=self.now)
        self.assertEqual(result, {'eligible': 1, 'added': 1, 'kept': 0, 'skipped': 6})
        self.assertEqual([row[0] for row in self.read(self.destination)], ['ordinary'])

    def test_unexpected_schema_and_sqlite_busy_fail_without_writes(self):
        self.insert(self.source, 'one', 'fixture')
        with closing(sqlite3.connect(self.source)) as writer:
            writer.execute('BEGIN EXCLUSIVE')
            with self.assertRaisesRegex(RuntimeError, 'in use'):
                merge_form_history(self.source, self.destination, apply=True, now=self.now)
        with closing(sqlite3.connect(self.destination)) as db, db:
            db.execute('ALTER TABLE autofill ADD COLUMN unexpected TEXT')
        with self.assertRaisesRegex(RuntimeError, 'schema'):
            merge_form_history(self.source, self.destination, apply=True, now=self.now)
        self.assertEqual(self.read(self.destination), [])

    def test_stable_snapshot_imports_through_an_idle_exclusive_source_lock(self):
        self.insert(self.source, 'catalog', 'snapshot fixture')
        before = self.source.read_bytes()
        with closing(sqlite3.connect(self.source)) as owner:
            owner.execute('BEGIN EXCLUSIVE')
            result = merge_form_history(self.source, self.destination, apply=True,
                                        now=self.now, snapshot_source=True)
        self.assertEqual(result, {'eligible': 1, 'added': 1, 'kept': 0, 'skipped': 0})
        self.assertEqual(self.source.read_bytes(), before)
        self.assertEqual(self.read(self.source), self.read(self.destination))

    def test_snapshot_refuses_in_progress_rollback_journal_and_wal_databases(self):
        self.insert(self.source, 'catalog', 'snapshot fixture')
        with closing(sqlite3.connect(self.source)) as owner:
            owner.execute('BEGIN EXCLUSIVE')
            owner.execute('UPDATE autofill SET count=2')
            with self.assertRaisesRegex(RuntimeError, 'journal'):
                merge_form_history(self.source, self.destination, apply=True,
                                   now=self.now, snapshot_source=True)
        with closing(sqlite3.connect(self.source)) as owner:
            self.assertEqual(owner.execute('PRAGMA journal_mode=WAL').fetchone()[0], 'wal')
        with self.assertRaisesRegex(RuntimeError, 'rollback'):
            merge_form_history(self.source, self.destination, apply=True,
                               now=self.now, snapshot_source=True)
        self.assertEqual(self.read(self.destination), [])

    def test_snapshot_accepts_zero_padding_but_refuses_unexplained_trailing_data(self):
        self.insert(self.source, 'catalog', 'snapshot fixture')
        image = self.source.read_bytes()
        page_size = int.from_bytes(image[16:18], 'big')
        self.source.write_bytes(image + bytes(page_size))
        result = merge_form_history(self.source, self.destination, apply=False,
                                    now=self.now, snapshot_source=True)
        self.assertEqual(result['added'], 1)
        self.source.write_bytes(image + b'X' + bytes(page_size - 1))
        with self.assertRaisesRegex(RuntimeError, 'inconsistent SQLite header'):
            merge_form_history(self.source, self.destination, apply=True,
                               now=self.now, snapshot_source=True)
        self.assertEqual(self.read(self.destination), [])

    def test_profile_resolution_and_running_lock(self):
        with profile_database(self.root, 'personal') as path:
            self.assertEqual(path, self.destination)
        with exclusive(self.root / '.instance.lock'):
            with self.assertRaisesRegex(RuntimeError, 'owns the profile'):
                with profile_database(self.root, 'personal'):
                    self.fail('the running profile must stay closed to migration')
        with self.assertRaisesRegex(RuntimeError, 'profile'):
            with profile_database(self.root, '../Default'):
                self.fail('unknown profile must be rejected')
        self.destination.parent.chmod(0o755)
        with self.assertRaisesRegex(RuntimeError, 'private directory'):
            with profile_database(self.root, 'personal'):
                self.fail('the destination profile must remain private')
