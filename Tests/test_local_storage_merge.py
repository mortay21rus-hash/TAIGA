"""Boundaries for merging closed Local Storage databases through private copies."""
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import merge_local_storage as storage


class LocalStorageMergeTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.source = self.root / 'source'
        self.baseline = self.root / 'baseline'
        self.destination = self.root / 'merged'
        for directory in (self.source, self.baseline):
            directory.mkdir(mode=0o700)
            (directory / 'LOCK').touch(mode=0o600)
            (directory / 'CURRENT').write_bytes(b'MANIFEST-000001\n')
            (directory / 'MANIFEST-000001').write_bytes(b'owned invalid fixture')

    def merge(self):
        return storage.merge(Path('/usr/bin/false'), self.source, self.baseline, self.destination)

    def test_failed_native_merge_leaves_both_inputs_and_output_boundary_intact(self):
        before = {path: path.read_bytes() for folder in (self.source, self.baseline) for path in folder.iterdir()}
        with self.assertRaisesRegex(RuntimeError, 'Native Local Storage merge failed'):
            self.merge()
        self.assertFalse(self.destination.exists())
        self.assertEqual(before, {path: path.read_bytes() for path in before})
        self.assertFalse(list(self.root.glob('.taiga-local-storage-*')))

    def test_failed_post_restart_verification_keeps_both_databases(self):
        before = {path: path.read_bytes() for folder in (self.source, self.baseline) for path in folder.iterdir()}
        with self.assertRaisesRegex(RuntimeError, 'data verification failed'):
            storage.verify_data(Path('/usr/bin/false'), self.source, self.baseline)
        self.assertEqual(before, {path: path.read_bytes() for path in before})

    def test_a_posix_lock_held_by_another_process_refuses_the_snapshot(self):
        code = '''import fcntl,sys
with open(sys.argv[1],'r+b') as lock:
 fcntl.lockf(lock,fcntl.LOCK_EX)
 print('locked',flush=True)
 sys.stdin.read()
'''
        with subprocess.Popen([sys.executable, '-c', code, str(self.source / 'LOCK')],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as process:
            self.assertEqual(process.stdout.readline().strip(), 'locked')
            with self.assertRaisesRegex(RuntimeError, 'Close the browser'):
                self.merge()
            process.stdin.close()
            process.wait(timeout=5)
        self.assertFalse(self.destination.exists())

    def test_symbolic_link_members_are_rejected_before_the_tool_runs(self):
        member = self.source / 'MANIFEST-000001'
        member.unlink()
        member.symlink_to(self.baseline / member.name)
        with self.assertRaisesRegex(RuntimeError, 'ordinary owned'):
            self.merge()
        self.assertFalse(self.destination.exists())

    def test_source_change_during_snapshot_refuses_the_result(self):
        original = storage.shutil.copy2

        def copy_and_change(source, destination, **options):
            result = original(source, destination, **options)
            (self.source / 'MANIFEST-000001').write_bytes(b'new source generation')
            return result

        with patch.object(storage.shutil, 'copy2', side_effect=copy_and_change):
            with self.assertRaisesRegex(RuntimeError, 'changed'):
                self.merge()
        self.assertFalse(self.destination.exists())

    def test_a_destination_inside_an_input_is_refused(self):
        self.destination = self.source / 'merged'
        with self.assertRaisesRegex(RuntimeError, 'distinct databases'):
            self.merge()
        self.assertFalse(self.destination.exists())

    def test_input_aliases_are_refused(self):
        with self.assertRaisesRegex(RuntimeError, 'distinct databases'):
            storage.merge(Path('/usr/bin/false'), self.source, self.source, self.destination)

    def previous(self):
        directory = self.root / 'previous'
        storage.shutil.copytree(self.source, directory)
        return directory

    def test_failed_delta_leaves_all_three_original_inputs_unchanged(self):
        previous = self.previous()
        before = {path: path.read_bytes() for folder in (previous, self.source, self.baseline)
                  for path in folder.iterdir()}
        with self.assertRaisesRegex(RuntimeError, 'Native Local Storage delta failed'):
            storage.merge_delta(Path('/usr/bin/false'), previous, self.source, self.baseline, self.destination)
        self.assertFalse(self.destination.exists())
        self.assertEqual(before, {path: path.read_bytes() for path in before})

    def test_delta_refuses_aliasing_the_previous_and_current_generations(self):
        with self.assertRaisesRegex(RuntimeError, 'distinct databases'):
            storage.merge_delta(Path('/usr/bin/false'), self.source, self.source, self.baseline, self.destination)
        self.assertFalse(self.destination.exists())

    def test_delta_also_requires_the_previous_generation_to_be_closed(self):
        previous = self.previous()
        code = '''import fcntl,sys
with open(sys.argv[1],'r+b') as lock:
 fcntl.lockf(lock,fcntl.LOCK_EX)
 print('locked',flush=True)
 sys.stdin.read()
'''
        with subprocess.Popen([sys.executable, '-c', code, str(previous / 'LOCK')],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as process:
            self.assertEqual(process.stdout.readline().strip(), 'locked')
            with self.assertRaisesRegex(RuntimeError, 'Close the browser'):
                storage.merge_delta(Path('/usr/bin/false'), previous, self.source, self.baseline, self.destination)
            process.stdin.close()
            process.wait(timeout=5)
        self.assertFalse(self.destination.exists())


if __name__ == '__main__':
    unittest.main()
