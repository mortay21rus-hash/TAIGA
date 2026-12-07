from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import engine_release as release
import taiga_update
from build_codec_engine import EnginePin
from update_platform import App


def extended(version, commit, time=1795466800348, **fields):
    return {'version': version, 'hashes': {'chromium': commit}, 'time': time,
            'channel': 'Extended', 'platform': 'Mac', **fields}


def cef_arm64(version, build, *, channel='stable'):
    major = version.split('.')[0]
    return {'cef_version': f'{major}.0.{build}+g123abcd+chromium-{version}',
            'chromium_version': version, 'channel': channel}


class EngineReleaseTests(unittest.TestCase):
    def setUp(self):
        self.pin = EnginePin('8078', '1' * 40, '156.0.8078.99', '2' * 40, '3' * 40)
        self.target = '156.0.8078.100'
        self.revision = '4' * 40
        self.app = App(Path('/fixture/TAIGA.app'), 'app.taiga.browser', 444, 'a' * 40, {
            'verified': True, 'chromiumVersion': self.pin.chromium_version,
            'chromiumCommit': self.pin.chromium_commit, 'cefCommit': self.pin.cef_commit,
        })
        self.index = {'macosarm64': {'versions': [
            cef_arm64('158.0.8127.89', 6),
            cef_arm64('156.0.8078.98', 29),
            cef_arm64('156.0.8078.99', 30),
            cef_arm64('156.0.8078.99', 31),
            cef_arm64('156.0.8078.102', 32, channel='beta'),
        ]}}

    def check(self, rows, *, tag_revision=None):
        tag = {'commit': tag_revision if tag_revision is not None else self.revision}
        with patch.object(release, 'inspect_app', return_value=self.app):
            with patch.object(release, 'fetch_json', side_effect=[rows, tag, self.index]) as get:
                result = release.check_engine_release([self.app.path], pin=self.pin)
        self.assertEqual(get.call_args_list[0].args, (release.DASH,))
        self.assertEqual(get.call_args_list[1].args,
                         (release.CHROMIUM_TAGS + result['release']['version'] + '?format=JSON',))
        self.assertTrue(get.call_args_list[1].kwargs['gitiles'])
        return result

    def test_same_branch_draft_uses_exact_verified_release_and_current_cef(self):
        result = self.check([
            extended('158.0.8127.90', '9' * 40, channel='Stable'),
            extended(self.target, '9' * 40, platform='Windows'),
            extended(self.target, self.revision), extended(self.pin.chromium_version, '2' * 40, time=1),
        ])
        candidate = EnginePin(**result['candidatePin'])
        self.assertEqual((candidate.chromium_version, candidate.chromium_commit), (self.target, self.revision))
        self.assertEqual((candidate.cef_commit, candidate.depot_commit), (self.pin.cef_commit, self.pin.depot_commit))
        self.assertEqual(result['applications'][0]['status'], 'behind')
        self.assertEqual(result['cef']['latestStableArm64']['version'], '158.0.8127.89')
        self.assertIn('156.0.31+', result['cef']['latestOnExtendedBranch']['cefVersion'])
        self.assertFalse(result['branchChangeRequired'])

    def test_current_version_with_different_commit_is_flagged(self):
        result = self.check([extended(self.pin.chromium_version, self.revision)])
        self.assertEqual(result['sourcePin']['status'], 'revisionMismatch')
        self.assertEqual(result['applications'][0]['status'], 'revisionMismatch')
        self.assertIsNone(result['candidatePin'])

    def test_new_extended_branch_requires_a_new_cef_pairing(self):
        result = self.check([extended('158.0.8127.89', self.revision)])
        self.assertTrue(result['branchChangeRequired'])
        self.assertIsNone(result['candidatePin'])

    def test_latest_publication_controls_the_channel_after_a_rollback(self):
        rows = [
            extended('156.0.8078.114', self.revision, time=100),
            extended('156.0.8078.109', self.revision, time=200),
        ]
        self.assertEqual(release.latest_extended_release(rows)['version'], '156.0.8078.109')

    def test_mismatched_official_revisions_stop_before_a_pin_is_proposed(self):
        with self.assertRaisesRegex(RuntimeError, 'release tag disagree'):
            self.check([extended(self.target, self.revision)], tag_revision='9' * 40)

    def test_cli_writes_the_candidate_pin_to_a_new_file(self):
        result = self.check([extended(self.target, self.revision)])
        with TemporaryDirectory() as directory:
            destination = Path(directory) / 'engine-pin.json'
            args = ['taiga_update.py', 'check-engine', '--app', str(self.app.path),
                    '--write-candidate-pin', str(destination)]
            stdout, stderr = StringIO(), StringIO()
            with patch.object(sys, 'argv', args), patch.object(release, 'check_engine_release', return_value=result):
                with redirect_stdout(stdout), redirect_stderr(stderr):
                    self.assertEqual(taiga_update.main(), 0)
                    written = destination.read_bytes()
                    self.assertEqual(json.loads(written), result['candidatePin'])
                    self.assertEqual(json.loads(stdout.getvalue())['candidatePinFile'], str(destination))
                    self.assertEqual(taiga_update.main(), 1)
                    self.assertEqual(destination.read_bytes(), written)
