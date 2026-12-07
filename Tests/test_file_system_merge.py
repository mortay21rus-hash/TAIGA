"""Reconcile real LevelDB origin maps and opaque per-origin file trees."""
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import merge_file_system as storage


@unittest.skipUnless(os.environ.get('TAIGA_FS_MERGE_TOOL') and os.environ.get('TAIGA_FS_FIXTURE_TOOL'),
                     'Build the pinned LevelDB maintenance tools for native map tests')
class FileSystemMergeTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.source, self.baseline, self.merged = [self.root / name for name in ('source', 'baseline', 'merged')]
        for directory in (self.source, self.baseline):
            directory.mkdir(mode=0o700)
        self.tool = Path(os.environ['TAIGA_FS_MERGE_TOOL'])
        self.fixture = Path(os.environ['TAIGA_FS_FIXTURE_TOOL'])

    def seed(self, folder, rows):
        subprocess.run([self.fixture, folder / 'Origins', *[item for row in rows.items() for item in row]],
                       check=True)

    def write(self, folder, name, value):
        file = folder / name
        file.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        file.write_bytes(value)

    def merge(self, baseline=True):
        return storage.merge(self.tool, self.source, self.baseline if baseline else None, self.merged)

    def test_matching_origin_replaces_files_and_new_origin_never_reuses_other_origin_or_orphan(self):
        self.seed(self.source, {'ORIGIN:https_shared.invalid_0':'000',
                               'ORIGIN:https_source.invalid_0':'001', 'LAST_PATH':'001'})
        self.seed(self.baseline, {'ORIGIN:https_target.invalid_0':'000',
                                 'ORIGIN:https_shared.invalid_0':'001', 'LAST_PATH':'001'})
        self.write(self.source, '000/t/data/file', b'source shared')
        self.write(self.source, '001/t/data/file', b'source only')
        self.write(self.baseline, '000/t/data/file', b'target independent')
        self.write(self.baseline, '001/t/data/old', b'stale target shared')
        self.write(self.baseline, '999/t/data/file', b'orphan target')
        before = storage.update.profile_hash(self.source), storage.update.profile_hash(self.baseline)
        result = self.merge()
        self.assertTrue(result['verified'])
        moves = dict(result['moves'])
        self.assertEqual(moves['000'], '001')
        self.assertEqual(moves['001'], '1000')
        self.assertEqual((self.merged / '001/t/data/file').read_bytes(), b'source shared')
        self.assertFalse((self.merged / '001/t/data/old').exists())
        self.assertEqual((self.merged / '1000/t/data/file').read_bytes(), b'source only')
        self.assertEqual((self.merged / '000/t/data/file').read_bytes(), b'target independent')
        self.assertEqual((self.merged / '999/t/data/file').read_bytes(), b'orphan target')
        self.assertEqual((storage.update.profile_hash(self.source), storage.update.profile_hash(self.baseline)), before)

    def test_missing_destination_store_is_created_from_source(self):
        self.seed(self.source, {'ORIGIN:https_source.invalid_0':'007', 'LAST_PATH':'007'})
        self.write(self.source, '007/t/data/file', b'original')
        result = self.merge(baseline=False)
        self.assertEqual(result['moves'], [['007', '000']])
        self.assertEqual((self.merged / '000/t/data/file').read_bytes(), b'original')

    def test_source_empty_origin_does_not_keep_stale_matching_target_files(self):
        self.seed(self.source, {'ORIGIN:https_shared.invalid_0':'000', 'LAST_PATH':'000'})
        self.seed(self.baseline, {'ORIGIN:https_shared.invalid_0':'001', 'LAST_PATH':'001'})
        self.write(self.baseline, '001/t/data/file', b'stale')
        self.merge()
        self.assertFalse((self.merged / '001').exists())

    def test_invalid_origin_path_cannot_escape_staging(self):
        self.seed(self.source, {'ORIGIN:https_source.invalid_0':'../outside', 'LAST_PATH':'001'})
        self.seed(self.baseline, {'LAST_PATH':'-1'})
        with self.assertRaisesRegex(RuntimeError, 'native File System'):
            self.merge()
        self.assertFalse(self.merged.exists())

    def test_duplicate_origin_path_is_rejected(self):
        self.seed(self.source, {'ORIGIN:https_first.invalid_0':'001',
                               'ORIGIN:https_second.invalid_0':'001', 'LAST_PATH':'001'})
        self.seed(self.baseline, {'LAST_PATH':'-1'})
        with self.assertRaisesRegex(RuntimeError, 'native File System'):
            self.merge()
        self.assertFalse(self.merged.exists())

    def test_unknown_origin_schema_is_not_silently_discarded(self):
        self.seed(self.source, {'LAST_PATH':'-1', 'FUTURE_SCHEMA':'2'})
        self.seed(self.baseline, {'LAST_PATH':'-1'})
        with self.assertRaisesRegex(RuntimeError, 'native File System'):
            self.merge()
        self.assertFalse(self.merged.exists())

    def test_unmapped_source_directory_is_not_silently_discarded(self):
        self.seed(self.source, {'LAST_PATH':'-1'})
        self.seed(self.baseline, {'LAST_PATH':'-1'})
        self.write(self.source, '004/t/data/file', b'unregistered source')
        with self.assertRaisesRegex(RuntimeError, 'unregistered'):
            self.merge()
        self.assertFalse(self.merged.exists())

    def test_symbolic_link_inside_source_is_rejected(self):
        self.seed(self.source, {'LAST_PATH':'-1'})
        self.seed(self.baseline, {'LAST_PATH':'-1'})
        (self.source / 'link').symlink_to(self.baseline)
        with self.assertRaisesRegex(RuntimeError, 'ordinary owned'):
            self.merge()
        self.assertFalse(self.merged.exists())


if __name__ == '__main__':
    unittest.main()
