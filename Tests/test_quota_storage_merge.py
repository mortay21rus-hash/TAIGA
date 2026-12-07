"""Actual SQLite quota identities must survive merging colliding directory IDs."""
from pathlib import Path
from contextlib import closing
import sqlite3
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import merge_quota_storage as storage


def quota(profile, rows, sequence=0):
    root = profile / 'WebStorage'
    root.mkdir(parents=True, mode=0o700)
    with closing(sqlite3.connect(root / 'QuotaManager')) as db:
        db.executescript('''CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
            INSERT INTO meta VALUES('version','11'),('last_compatible_version','11'),('IsBucketsBootstrapped','1');
            CREATE TABLE buckets(id INTEGER PRIMARY KEY AUTOINCREMENT,storage_key TEXT NOT NULL,
              host TEXT NOT NULL,name TEXT NOT NULL,use_count INTEGER NOT NULL,last_accessed INTEGER NOT NULL,
              last_modified INTEGER NOT NULL,expiration INTEGER NOT NULL,quota INTEGER NOT NULL,
              persistent INTEGER NOT NULL,durability INTEGER NOT NULL) STRICT;
            CREATE UNIQUE INDEX buckets_by_storage_key ON buckets(storage_key,name);''')
        for ident, key, name in rows:
            db.execute('INSERT INTO buckets VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                       (ident, key, 'fixture.invalid', name, 2, 100, 200, 0, 0, 0, 0))
        db.execute("UPDATE sqlite_sequence SET seq=max(seq,?) WHERE name='buckets'", (sequence,))
        db.commit()


def file(profile, relative, data):
    path = profile / relative
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    path.write_bytes(data)


class QuotaStorageMergeTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.source, self.baseline, self.merged = [self.root / name for name in ('source', 'baseline', 'merged')]
        self.source.mkdir(mode=0o700)
        self.baseline.mkdir(mode=0o700)

    def test_colliding_ids_keep_matching_bucket_independent_partition_and_unrelated_components(self):
        source_key = 'https://same.invalid/'
        partition = source_key + '^0https://other.invalid'
        quota(self.source, [(3, source_key, '_default'), (4, partition, 'notes')])
        quota(self.baseline, [(3, 'https://target.invalid/', '_default'), (8, source_key, '_default')], sequence=17)
        file(self.source, 'WebStorage/3/IndexedDB/fixture', b'source matching IDB')
        file(self.source, 'WebStorage/4/FileSystem/fixture', b'source partition')
        file(self.baseline, 'WebStorage/3/FileSystem/fixture', b'target only')
        file(self.baseline, 'WebStorage/8/FileSystem/fixture', b'target component only')
        file(self.baseline, 'WebStorage/8/IndexedDB/obsolete', b'obsolete target IDB')
        file(self.baseline, 'WebStorage/23/FileSystem/orphan', b'unmapped target data')
        # Replacing an existing IDB group must also remove its obsolete blob half.
        file(self.source, 'IndexedDB/https_same.invalid_0.indexeddb.leveldb/source', b'new IDB')
        file(self.baseline, 'IndexedDB/https_same.invalid_0.indexeddb.leveldb/old', b'old IDB')
        file(self.baseline, 'IndexedDB/https_same.invalid_0.indexeddb.blob/old', b'old blob')
        file(self.baseline, 'IndexedDB/https_target.invalid_0.indexeddb.leveldb/keep', b'target IDB')
        proof = storage.merge(self.source, self.baseline, self.merged)
        with closing(sqlite3.connect(self.merged / 'WebStorage/QuotaManager')) as db:
            rows = db.execute('SELECT id,storage_key,name FROM buckets ORDER BY id').fetchall()
        self.assertIn((8, source_key, '_default'), rows)
        self.assertIn((3, 'https://target.invalid/', '_default'), rows)
        new_id = next(row[0] for row in rows if row[1] == partition)
        self.assertGreater(new_id, 23)
        self.assertEqual((self.merged / f'WebStorage/{new_id}/FileSystem/fixture').read_bytes(), b'source partition')
        self.assertEqual((self.merged / 'WebStorage/3/FileSystem/fixture').read_bytes(), b'target only')
        self.assertEqual((self.merged / 'WebStorage/8/FileSystem/fixture').read_bytes(), b'target component only')
        self.assertEqual((self.merged / 'WebStorage/8/IndexedDB/fixture').read_bytes(), b'source matching IDB')
        self.assertFalse((self.merged / 'WebStorage/8/IndexedDB/obsolete').exists())
        self.assertTrue((self.merged / 'WebStorage/23/FileSystem/orphan').is_file())
        self.assertFalse((self.merged / 'IndexedDB/https_same.invalid_0.indexeddb.blob').exists())
        self.assertEqual((self.merged / 'IndexedDB/https_target.invalid_0.indexeddb.leveldb/keep').read_bytes(), b'target IDB')
        self.assertEqual(proof['sourceBuckets'], 2)
        self.assertTrue(proof['verified'])
        self.assertTrue((self.baseline / 'IndexedDB/https_same.invalid_0.indexeddb.blob/old').exists())
        self.assertTrue((self.baseline / 'WebStorage/8/IndexedDB/obsolete').exists())

    def empty_profiles(self):
        quota(self.source, [(3, 'https://same.invalid/', '_default')])
        quota(self.baseline, [(8, 'https://same.invalid/', '_default')])

    def test_cache_index_remaps_only_bucket_id_and_preserves_binary_unknown_fields(self):
        self.empty_profiles()
        key = b'https://same.invalid/'
        prefix = b'\x0a\x07\x0a\x05cache\x1a' + bytes([len(key)]) + key
        suffix = b'\x28\x01\xaa\x06\x05\x00\xffABC'
        index = prefix + b'\x20\x03' + suffix
        file(self.source, 'WebStorage/3/CacheStorage/index.txt', index)
        file(self.source, 'WebStorage/3/CacheStorage/opaque/entry', b'opaque payload')
        storage.merge(self.source, self.baseline, self.merged)
        self.assertEqual((self.merged / 'WebStorage/8/CacheStorage/index.txt').read_bytes(), prefix + b'\x20\x08' + suffix)
        self.assertEqual((self.source / 'WebStorage/3/CacheStorage/index.txt').read_bytes(), index)
        self.assertEqual((self.merged / 'WebStorage/8/CacheStorage/opaque/entry').read_bytes(), b'opaque payload')

    def test_truncated_cache_protobuf_refuses_the_complete_preparation(self):
        self.empty_profiles()
        file(self.source, 'WebStorage/3/CacheStorage/index.txt', b'\x1a\xff')
        with self.assertRaisesRegex(RuntimeError, 'CacheStorage'):
            storage.merge(self.source, self.baseline, self.merged)
        self.assertFalse(self.merged.exists())
        self.assertFalse(list(self.root.glob('.taiga-quota-*')))

    def test_unknown_quota_version_keeps_originals_and_no_result(self):
        self.empty_profiles()
        with closing(sqlite3.connect(self.source / 'WebStorage/QuotaManager')) as db:
            db.execute("UPDATE meta SET value='12' WHERE key='version'")
            db.commit()
        before = storage.update.profile_hash(self.source)
        with self.assertRaisesRegex(RuntimeError, 'quota version'):
            storage.merge(self.source, self.baseline, self.merged)
        self.assertFalse(self.merged.exists())
        self.assertEqual(storage.update.profile_hash(self.source), before)

    def test_open_native_quota_database_is_refused(self):
        self.empty_profiles()
        with closing(sqlite3.connect(self.source / 'WebStorage/QuotaManager')) as db:
            db.execute('SELECT * FROM meta').fetchall()
            with self.assertRaisesRegex(RuntimeError, 'Close the browser'):
                storage.merge(self.source, self.baseline, self.merged)
        self.assertFalse(self.merged.exists())

    def test_symbolic_link_in_bucket_is_refused(self):
        self.empty_profiles()
        file(self.source, 'WebStorage/3/FileSystem/fixture', b'private source')
        item = self.source / 'WebStorage/3/FileSystem/link'
        item.symlink_to(self.baseline / 'WebStorage/QuotaManager')
        with self.assertRaisesRegex(RuntimeError, 'ordinary owned'):
            storage.merge(self.source, self.baseline, self.merged)
        self.assertFalse(self.merged.exists())

    def test_unregistered_source_directory_is_not_silently_dropped(self):
        self.empty_profiles()
        file(self.source, 'WebStorage/91/FileSystem/fixture', b'unregistered source')
        with self.assertRaisesRegex(RuntimeError, 'unregistered quota bucket'):
            storage.merge(self.source, self.baseline, self.merged)
        self.assertFalse(self.merged.exists())


if __name__ == '__main__':
    unittest.main()
