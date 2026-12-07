from contextlib import closing
from pathlib import Path
import hashlib
import sqlite3
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import import_address_profiles as importer

ADDRESS = '''CREATE TABLE addresses(guid VARCHAR PRIMARY KEY,use_count INTEGER NOT NULL DEFAULT 0,
use_date INTEGER NOT NULL DEFAULT 0,date_modified INTEGER NOT NULL DEFAULT 0,language_code VARCHAR,
label VARCHAR,initial_creator_id INTEGER DEFAULT 0,record_type INTEGER)'''
TOKENS = '''CREATE TABLE address_type_tokens(guid VARCHAR,type INTEGER,value VARCHAR,
verification_status INTEGER DEFAULT 0,observations BLOB,PRIMARY KEY(guid,type))'''
A = '00000000-0000-4000-8000-000000000001'
B = '00000000-0000-4000-8000-000000000002'
C = '00000000-0000-4000-8000-000000000003'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def create(path, profiles=(), source=False):
    with closing(sqlite3.connect(path)) as db, db:
        db.execute('CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY,value LONGVARCHAR)')
        db.executemany('INSERT INTO meta VALUES(?,?)', [('version', '158'), ('last_compatible_version', '158')])
        db.execute(ADDRESS)
        db.execute(TOKENS)
        if not source:
            db.execute('CREATE TABLE opaque_other(id INTEGER PRIMARY KEY,value BLOB)')
            db.execute('INSERT INTO opaque_other VALUES(1,?)', (b'independent encrypted bytes',))
        for guid, name, kind in profiles:
            db.execute('INSERT INTO addresses VALUES(?,7,123,124,?,?,70073,?)', (guid, '', '', kind))
            db.execute('INSERT INTO address_type_tokens VALUES(?,7,?,4,?)', (guid, name, b''))
    path.chmod(0o600)


def contents(path):
    with closing(sqlite3.connect(path)) as db, db:
        return {name: db.execute('SELECT * FROM "' + name + '" ORDER BY 1').fetchall()
            for (name,) in db.execute("SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name").fetchall()}


class AddressImportTests(unittest.TestCase):
    def setUp(self):
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.source, self.target = self.root / 'source', self.root / 'target'

    def test_preview_is_read_only_and_apply_replay_is_add_only(self):
        create(self.source, [(A, 'Fixture A', 0), (B, 'Fixture B', 0)], source=True)
        create(self.target, [(C, 'Existing', 0)])
        old = contents(self.target)
        before = digest(self.source), digest(self.target)
        preview = importer.merge_address_profiles(self.source, self.target, apply=False)
        self.assertEqual(preview['added'], 2)
        self.assertEqual(before, (digest(self.source), digest(self.target)))
        result = importer.merge_address_profiles(self.source, self.target, apply=True)
        self.assertEqual(result['added'], 2)
        self.assertEqual(contents(self.target)['opaque_other'], old['opaque_other'])
        self.assertIn(old['addresses'][0], contents(self.target)['addresses'])
        stable = contents(self.target)
        replay = importer.merge_address_profiles(self.source, self.target, apply=True)
        self.assertEqual((replay['added'], replay['kept']), (0, 2))
        self.assertEqual(contents(self.target), stable)

    def test_semantic_duplicate_keeps_independent_guid_and_usage_metadata(self):
        create(self.source, [(A, 'Fixture', 0)], source=True)
        create(self.target, [(B, 'Fixture', 0)])
        with closing(sqlite3.connect(self.target)) as db, db:
            db.execute('UPDATE addresses SET use_count=99,date_modified=987')
            db.execute('UPDATE address_type_tokens SET verification_status=1,observations=?', (b'current observations',))
        before = contents(self.target)
        result = importer.merge_address_profiles(self.source, self.target, apply=True)
        self.assertEqual((result['added'], result['kept']), (0, 1))
        self.assertEqual(contents(self.target), before)

    def test_conflicting_guid_aborts_without_partial_additions(self):
        create(self.source, [(A, 'New first', 0), (C, 'Different', 0)], source=True)
        create(self.target, [(C, 'Existing', 0)])
        before = contents(self.target)
        with self.assertRaises(RuntimeError):
            importer.merge_address_profiles(self.source, self.target, apply=True)
        self.assertEqual(contents(self.target), before)

    def test_account_source_and_payment_token_are_rejected(self):
        for field in ('account', 'payment'):
            with self.subTest(field=field):
                source, target = self.root / (field + 'source'), self.root / (field + 'target')
                create(source, [(A, 'Fixture', 1 if field == 'account' else 0)], source=True)
                create(target)
                if field == 'payment':
                    with closing(sqlite3.connect(source)) as db, db:
                        db.execute('UPDATE address_type_tokens SET type=52')
                before = contents(target)
                with self.assertRaises(RuntimeError):
                    importer.merge_address_profiles(source, target, apply=True)
                self.assertEqual(contents(target), before)

    def test_existing_account_data_is_preserved_but_not_reused_as_local(self):
        create(self.source, [(A, 'Fixture', 0)], source=True)
        create(self.target, [(B, 'Fixture', 1)])
        old = contents(self.target)['addresses'][0]
        self.assertEqual(importer.merge_address_profiles(self.source, self.target, apply=True)['added'], 1)
        self.assertIn(old, contents(self.target)['addresses'])

    def test_schema_meta_and_capsule_scope_are_checked_before_writes(self):
        for field in ('version', 'schema', 'extra', 'orphan', 'trigger'):
            with self.subTest(field=field):
                source, target = self.root / (field + 'source'), self.root / (field + 'target')
                create(source, [(A, 'Fixture', 0)], source=True)
                create(target)
                with closing(sqlite3.connect(source)) as db, db:
                    if field == 'version': db.execute("UPDATE meta SET value='159' WHERE key='version'")
                    if field == 'schema': db.execute('ALTER TABLE addresses ADD COLUMN unsupported TEXT')
                    if field == 'extra': db.execute('CREATE TABLE credit_cards(secret BLOB)')
                    if field == 'orphan': db.execute('UPDATE address_type_tokens SET guid=?', (B,))
                    if field == 'trigger': db.execute('CREATE TRIGGER bad AFTER INSERT ON addresses BEGIN DELETE FROM addresses;END')
                before = contents(target)
                with self.assertRaises(RuntimeError):
                    importer.merge_address_profiles(source, target, apply=True)
                self.assertEqual(contents(target), before)

    def test_target_triggers_and_hash_mismatches_are_rejected(self):
        create(self.source, [(A, 'Fixture', 0)], source=True)
        create(self.target)
        before = contents(self.target)
        with self.assertRaises(RuntimeError):
            importer.merge_address_profiles(self.source, self.target, apply=True, expected_source='0' * 64)
        with self.assertRaises(RuntimeError):
            importer.merge_address_profiles(self.source, self.target, apply=True, expected_destination='0' * 64)
        self.assertEqual(contents(self.target), before)
        with closing(sqlite3.connect(self.target)) as db, db:
            db.execute('CREATE TRIGGER bad AFTER INSERT ON addresses BEGIN DELETE FROM opaque_other;END')
        with self.assertRaises(RuntimeError):
            importer.merge_address_profiles(self.source, self.target, apply=True)

    def test_actual_sql_failure_rolls_back_both_tables(self):
        create(self.source, [(A, 'Fixture', 0)], source=True)
        create(self.target, [(C, 'Existing', 0)])
        before = contents(self.target)
        original_connect = sqlite3.connect
        def connect(*args, **kwargs):
            db = original_connect(*args, **kwargs)
            if str(args[0]).startswith(self.target.as_uri()):
                db.set_authorizer(lambda action, table, *_: sqlite3.SQLITE_DENY
                    if action == sqlite3.SQLITE_INSERT and table == 'address_type_tokens' else sqlite3.SQLITE_OK)
            return db
        with patch.object(importer.sqlite3, 'connect', side_effect=connect):
            with self.assertRaises(RuntimeError):
                importer.merge_address_profiles(self.source, self.target, apply=True)
        self.assertEqual(contents(self.target), before)

    def test_nonempty_journal_is_not_recovered_by_the_importer(self):
        create(self.source, [(A, 'Fixture', 0)], source=True)
        create(self.target)
        self.target.with_name('target-journal').write_bytes(b'pending native transaction' * 32)
        before = digest(self.target)
        with self.assertRaises(RuntimeError):
            importer.merge_address_profiles(self.source, self.target, apply=True)
        self.assertEqual(digest(self.target), before)


if __name__ == '__main__':
    unittest.main()
