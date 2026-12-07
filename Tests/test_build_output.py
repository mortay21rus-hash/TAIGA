import importlib.util
import json
import pathlib
import plistlib
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('check_build_output', pathlib.Path(__file__).resolve().parents[1] / 'Scripts/check_build_output.py')
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


class BuildOutputTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        root = pathlib.Path(self.scratch.name)
        self.app = root / 'TAIGA.app'
        self.directory = root / 'data'
        (self.app / 'Contents').mkdir(parents=True)
        self.directory.mkdir()
        self.bundle = 'app.taiga.browser.dev'
        (self.app / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': self.bundle}))
        self.marker = self.directory / 'storage-version.json'
        self.marker.write_text(json.dumps({'service': 'TAIGA ' + self.bundle + ' Storage v2 ' + 'a' * 40}))

    def test_current_signed_owner_is_kept(self):
        before = self.marker.read_bytes()
        with patch.object(guard, 'code_hash', return_value='a' * 40):
            with self.assertRaises(RuntimeError):
                guard.check_output(self.app, self.directory, self.bundle)
        self.assertEqual(before, self.marker.read_bytes())
        self.assertTrue((self.app / 'Contents/Info.plist').exists())

    def test_old_staging_bundle_can_be_rebuilt(self):
        with patch.object(guard, 'code_hash', return_value='b' * 40):
            guard.check_output(self.app, self.directory, self.bundle)

    def test_fresh_candidate_does_not_need_the_existing_storage_key(self):
        guard.check_output(self.app.with_name('New Candidate.app'), self.directory, self.bundle)

    def test_unknown_storage_marker_fails_closed(self):
        self.marker.write_text('{}')
        with self.assertRaises(RuntimeError):
            guard.check_output(self.app, self.directory, self.bundle)

    def test_legacy_profile_without_a_marker_keeps_its_app(self):
        self.marker.unlink()
        (self.directory / 'Chromium').mkdir()
        with self.assertRaises(RuntimeError):
            guard.check_output(self.app, self.directory, self.bundle)

    def test_signature_lookup_failure_cannot_destroy_the_owner(self):
        with patch.object(guard, 'code_hash', return_value=None):
            with self.assertRaises(RuntimeError):
                guard.check_output(self.app, self.directory, self.bundle)

    def test_another_app_is_never_used_as_build_output(self):
        with self.assertRaises(RuntimeError):
            guard.check_output(self.app, self.directory, 'app.another.browser')


if __name__ == '__main__':
    unittest.main()
