import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from import_site_permissions import merge_site_permissions, profile_preferences
from taiga_update import exclusive

MIC = 'media_stream_mic'
CLIP = 'clipboard'
LOCAL = 'loopback_network'
PICKER = 'file_system_last_picked_directory'
ORIGIN = 'https://meet.example.test:443,*'
OTHER = 'https://other.example.test:8443,*'


def prefs(exceptions, **settings):
    return {'profile': {'content_settings': {'exceptions': exceptions}, **settings},
            'unrelated': {'flag': False, 'name': 'Fixture'}}


class SitePermissionImportTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.source = self.root / 'source' / 'Preferences'
        self.target = self.root / 'Chromium' / 'Default' / 'Preferences'
        self.backup = self.root / 'Preferences.before'
        (self.root / '.instance.lock').touch(mode=0o600)
        for path in (self.source, self.target):
            path.parent.mkdir(mode=0o700, parents=True)
            self.put(path, prefs({}))

    def put(self, path, value):
        path.write_text(json.dumps(value))
        path.chmod(0o600)

    def merge(self, apply=False):
        return merge_site_permissions(self.source, self.target, backup=self.backup if apply else None)

    def test_repeats_and_preserves_target_choice_and_source_bytes(self):
        self.put(self.source, prefs({MIC: {ORIGIN: {'setting': 1, 'last_used': '123'},
                                          OTHER: {'setting': 1, 'last_modified': '456'}},
                                     CLIP: {ORIGIN: {'setting': 2}},
                                     'file_system_access_chooser_data': {ORIGIN: {'setting': {'key': 'fixture'}}}}))
        self.put(self.target, prefs({MIC: {ORIGIN: {'setting': 2, 'last_modified': 'old'}}}))
        original = self.target.read_bytes()
        source = self.source.read_bytes()
        preview = self.merge()
        self.assertEqual(self.target.read_bytes(), original)
        self.assertFalse(self.backup.exists())
        self.assertEqual(preview[MIC]['add'], 1)
        self.assertEqual(preview[MIC]['keepDifferent'], 1)
        self.assertEqual(self.merge(True), preview)
        result = json.loads(self.target.read_bytes())
        self.assertEqual(result, prefs({MIC: {ORIGIN: {'setting': 2, 'last_modified': 'old'},
                                               OTHER: {'setting': 1}},
                                        CLIP: {ORIGIN: {'setting': 2}}}))
        self.assertEqual(self.backup.read_bytes(), original)
        self.assertEqual(self.backup.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.source.read_bytes(), source)
        self.assertEqual(sum(count['add'] for count in self.merge(True).values()), 0)

    def test_does_not_broaden_scopes_or_copy_temporary_rules(self):
        self.put(self.source, prefs({MIC: {
            'https://[*.]example.test:443,*': {'setting': 1},
            'https://example.test:443,https://embed.test:443': {'setting': 1},
            'https://name@example.test:443,*': {'setting': 1},
            'https://a.example.test:443,*': {'setting': 1, 'expiration': '123'},
            'https://b.example.test:443,*': {'setting': True},
            'https://c.example.test:443,*': {'setting': 3},
            'http://d.example.test:80,*': {'setting': 1},
            'https://e.example.test:443/path,*': {'setting': 1},
        }}))
        result = self.merge(True)
        self.assertEqual(result[MIC]['unsupported'], 8)
        self.assertEqual(json.loads(self.target.read_bytes()), prefs({}))
        self.assertFalse(self.backup.exists())

    def test_picker_folders_merge_without_copying_file_access_grants(self):
        default = {'path': '/Users/fixture/Photo Sets', 'path-type': 0,
                   'display-name': 'Photo Sets', 'timestamp': '13400000000000000'}
        custom = {**default, 'path': '/Users/fixture/Exports', 'display-name': 'Exports'}
        chosen = {**default, 'path': '/Users/fixture/Current', 'display-name': 'Current'}
        grants = 'file_system_access_chooser_data'
        self.put(self.source, prefs({
            PICKER: {ORIGIN: {'setting': {'default-id': default, 'custom-id-photos': custom}},
                     OTHER: {'setting': {'default-id': default}}},
            grants: {ORIGIN: {'setting': {'fixture': True}}}
        }))
        self.put(self.target, prefs({PICKER: {ORIGIN: {
            'setting': {'default-id': chosen}, 'last_modified': '123'}}}))
        source = self.source.read_bytes()
        before = self.target.read_bytes()
        preview = self.merge()
        self.assertEqual(preview[PICKER]['add'], 2)
        self.assertEqual(preview[PICKER]['keepDifferent'], 1)
        self.assertEqual(self.target.read_bytes(), before)
        self.assertEqual(self.merge(True), preview)
        self.assertEqual(json.loads(self.target.read_bytes()), prefs({
            PICKER: {ORIGIN: {'setting': {'default-id': chosen, 'custom-id-photos': custom},
                              'last_modified': '123'},
                     OTHER: {'setting': {'default-id': default}}}
        }))
        self.assertEqual(self.backup.read_bytes(), before)
        self.assertEqual(self.source.read_bytes(), source)
        self.assertEqual(self.merge()[PICKER]['keepSame'], 2)
        self.assertEqual(self.merge()[PICKER]['add'], 0)

    def test_picker_rejects_shared_scopes_and_nonlocal_folders(self):
        folder = {'path': '/Users/fixture/Photos', 'path-type': 0, 'timestamp': '1'}
        self.put(self.source, prefs({
            PICKER: {
                ORIGIN: {'setting': {
                    'default-id': {**folder, 'path-type': 1},
                    'custom-id-traversal': {**folder, 'path': '/Users/fixture/../Photos'},
                    'custom-id-invalid picker': folder,
                }},
                'https://[*.]example.test:443,*': {'setting': {'default-id': folder}},
                'http://external.example.test:80,*': {'setting': {'default-id': folder}},
                'http://127.0.0.1:8000,*': {'setting': {'default-id': folder}},
            }
        }))
        result = self.merge(True)
        self.assertEqual(result[PICKER]['add'], 1)
        self.assertEqual(result[PICKER]['unsupported'], 5)
        self.assertEqual(json.loads(self.target.read_bytes()), prefs({
            PICKER: {'http://127.0.0.1:8000,*': {'setting': {'default-id': folder}}}
        }))

    def test_unresolved_wildcard_and_default_rules_keep_destination_policy(self):
        self.put(self.source, prefs({MIC: {ORIGIN: {'setting': 1}},
                                     CLIP: {ORIGIN: {'setting': 1}}}))
        self.put(self.target, prefs({MIC: {'https://[*.]example.test:443,*': {'setting': 2}}},
                                    default_content_setting_values={CLIP: 2}))
        before = self.target.read_bytes()
        report = self.merge(True)
        self.assertEqual(report[MIC]['covered'], 1)
        self.assertEqual(report[CLIP]['covered'], 1)
        self.assertEqual(self.target.read_bytes(), before)

    def test_invalid_destination_or_existing_backup_fails_without_mutation(self):
        self.put(self.source, prefs({MIC: {ORIGIN: {'setting': 1}}}))
        self.put(self.target, prefs({MIC: False}))
        before = self.target.read_bytes()
        with self.assertRaises(RuntimeError):
            self.merge(True)
        self.assertEqual(self.target.read_bytes(), before)
        self.put(self.target, prefs({}))
        before = self.target.read_bytes()
        self.backup.touch(mode=0o600)
        with self.assertRaises(FileExistsError):
            self.merge(True)
        self.assertEqual(self.target.read_bytes(), before)

    def test_requires_exclusive_profile_and_clear_update_marker(self):
        with exclusive(self.root / '.instance.lock'):
            with self.assertRaisesRegex(RuntimeError, 'owns the profile'):
                with profile_preferences(self.root, 'personal'):
                    self.fail('A live profile cannot be edited')
        (self.root / '.instance.lock').write_text('interrupted update')
        with self.assertRaisesRegex(RuntimeError, 'recover'):
            with profile_preferences(self.root, 'personal'):
                self.fail('An interrupted update cannot be edited')
