import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from v8_profiles import ensure_v8_profiles

REVISION = 'a' * 40


class V8ProfileRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='taiga-v8-profile-test-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        header = self.root / 'v8/include/v8-version.h'
        header.parent.mkdir(parents=True)
        header.write_text('#define V8_MAJOR_VERSION 15\n#define V8_MINOR_VERSION 6\n#define V8_BUILD_NUMBER 75\n#define V8_PATCH_LEVEL 63\n')
        (self.root / 'DEPS').write_text("'v8_revision': '" + REVISION + "',\n")
        self.folder = self.root / 'v8/tools/builtins-pgo/profiles'
        self.folder.mkdir(parents=True)
        self.git = patch('v8_profiles.subprocess.check_output', return_value=REVISION + '\n')
        self.git.start(); self.addCleanup(self.git.stop)
        self.calls = []

    def fetch(self, url, limit):
        self.calls.append(url)
        if url.endswith('meta.json'):
            return json.dumps({'version': '15.6.75.63', 'revision': REVISION, 'profile': ['x64', 'x86']}).encode()
        return b'owned profile fixture\n'

    def test_stale_profile_is_replaced_by_the_exact_checkout_version(self):
        (self.folder / 'meta.json').write_text(json.dumps({'version': '15.6.75.36', 'revision': 'b' * 40, 'profile': ['x64']}))
        (self.folder / 'x64.profile').write_bytes(b'old profile')
        receipt = ensure_v8_profiles(self.root, self.fetch)
        self.assertTrue(receipt['downloaded'])
        self.assertEqual(receipt['version'], '15.6.75.63')
        self.assertEqual(receipt['revision'], REVISION)
        self.assertEqual((self.folder / 'x64.profile').read_bytes(), b'owned profile fixture\n')
        self.assertTrue(all('/15.6.75.63/' in url for url in self.calls))

    def test_verified_cache_needs_no_network_and_corruption_is_repaired(self):
        ensure_v8_profiles(self.root, self.fetch)
        self.calls.clear()
        self.assertFalse(ensure_v8_profiles(self.root, self.fetch)['downloaded'])
        self.assertEqual(self.calls, [])
        (self.folder / 'x64.profile').write_bytes(b'damaged')
        self.assertTrue(ensure_v8_profiles(self.root, self.fetch)['downloaded'])
        self.assertEqual((self.folder / 'x64.profile').read_bytes(), b'owned profile fixture\n')

    def test_wrong_upstream_revision_leaves_existing_inputs_intact(self):
        (self.folder / 'x64.profile').write_bytes(b'keep owned previous input')
        def wrong(url, limit):
            return json.dumps({'version': '15.6.75.63', 'revision': 'c' * 40, 'profile': ['x64']}).encode()
        with self.assertRaisesRegex(RuntimeError, 'revision'):
            ensure_v8_profiles(self.root, wrong)
        self.assertEqual((self.folder / 'x64.profile').read_bytes(), b'keep owned previous input')


if __name__ == '__main__':
    unittest.main()
