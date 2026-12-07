"""Selected extension settings must survive a cold, identity-bound transfer."""
import importlib.util
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from merge_service_workers import database_rows, write_database
import taiga_update as update

spec = importlib.util.find_spec('merge_extension_storage')
if spec:
    import merge_extension_storage as storage
else:
    storage = None

ID = 'adjafimgpcmamlejcmfddlakenbeophh'  # Public-key identity of AQID.
OTHER = 'b' * 32
AREAS = ('Local Extension Settings', 'Sync Extension Settings')


@unittest.skipUnless(os.environ.get('TAIGA_LEVELDB_SNAPSHOT_TOOL'), 'Build the pinned native snapshot tool')
class ExtensionStorageMergeTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(storage, 'Implement cold extension local/sync-area transfer')
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.source, self.baseline, self.output = (self.root / name for name in ('source', 'baseline', 'output'))
        self.tool = Path(os.environ['TAIGA_LEVELDB_SNAPSHOT_TOOL'])
        for profile in (self.source, self.baseline):
            profile.mkdir(mode=0o700)
            package = profile / 'Extensions' / ID / '1.0_0'
            package.mkdir(parents=True)
            manifest = {'manifest_version':3, 'version':'1.0', 'name':'Owned fixture', 'key':'AQID'}
            (package / 'manifest.json').write_text(json.dumps(manifest))
            (profile / 'Secure Preferences').write_text(json.dumps({'extensions':{'settings':{
                ID:{'manifest':manifest, 'path':ID+'/1.0_0', 'disable_reasons':[]}}}}))

    def seed(self, profile, area, identifier, rows):
        folder = profile / area / identifier
        folder.parent.mkdir(mode=0o700, exist_ok=True)
        write_database(self.tool, folder, rows)
        return folder

    def merge(self, ids=(ID,)):
        return storage.merge(self.tool, self.source, self.baseline, self.output, ids)

    def test_complete_source_areas_replace_obsolete_keys_and_keep_other_extensions(self):
        for area in AREAS:
            self.seed(self.source, area, ID, {b'choice':b'{"text":"source","nested":[1,true,null]}', b'empty':b'""'})
            self.seed(self.baseline, area, ID, {b'choice':b'"old"', b'obsolete':b'true'})
            self.seed(self.baseline, area, OTHER, {b'private':b'"independent"'})
            self.seed(self.source, area, OTHER, {b'unselected':b'"must not import"'})
        hashes = update.profile_hash(self.source), update.profile_hash(self.baseline)
        proof = self.merge()
        for area in AREAS:
            self.assertEqual(database_rows(self.tool, self.output/area/ID),
                             {b'choice':b'{"text":"source","nested":[1,true,null]}', b'empty':b'""'})
            self.assertEqual(database_rows(self.tool, self.output/area/OTHER), {b'private':b'"independent"'})
        self.assertEqual(hashes, (update.profile_hash(self.source), update.profile_hash(self.baseline)))
        self.assertTrue(proof['verified'])
        self.assertNotIn('nested', json.dumps(proof))
        self.assertEqual(proof['sourceStores'], 2)

    def test_missing_source_area_does_not_erase_destination_settings(self):
        self.seed(self.source, AREAS[0], ID, {b'local':b'17'})
        self.seed(self.baseline, AREAS[1], ID, {b'keep':b'["sync"]'})
        self.merge()
        self.assertEqual(database_rows(self.tool, self.output/AREAS[1]/ID), {b'keep':b'["sync"]'})

    def test_disabled_source_is_refused_without_publishing_any_destination(self):
        path = self.source/'Secure Preferences';prefs = json.loads(path.read_text())
        prefs['extensions']['settings'][ID]['disable_reasons'] = [1]
        path.write_text(json.dumps(prefs))
        with self.assertRaisesRegex(RuntimeError, 'enabled'):
            self.merge()
        self.assertFalse(self.output.exists())

    def test_a_different_target_version_is_refused(self):
        path = self.baseline/'Extensions'/ID/'1.0_0/manifest.json'
        manifest = json.loads(path.read_text());manifest['version'] = '2.0';path.write_text(json.dumps(manifest))
        with self.assertRaisesRegex(RuntimeError, 'version'):
            self.merge()
        self.assertFalse(self.output.exists())

    def test_wrong_public_key_identity_is_refused(self):
        path = self.source/'Extensions'/ID/'1.0_0/manifest.json'
        manifest = json.loads(path.read_text());manifest['key'] = 'BAUG';path.write_text(json.dumps(manifest))
        with self.assertRaisesRegex(RuntimeError, 'identity'):
            self.merge()

    def test_malformed_value_refuses_the_whole_generation_without_resetting_inputs(self):
        self.seed(self.source, AREAS[0], ID, {b'bad':b'not JSON'})
        self.seed(self.baseline, AREAS[0], ID, {b'keep':b'"previous"'})
        hashes = update.profile_hash(self.source), update.profile_hash(self.baseline)
        with self.assertRaisesRegex(RuntimeError, 'JSON'):
            self.merge()
        self.assertFalse(self.output.exists())
        self.assertEqual(hashes, (update.profile_hash(self.source), update.profile_hash(self.baseline)))

    def test_extension_identifier_cannot_select_an_external_path(self):
        for ids in (('../outside',), (ID, ID), ()):
            with self.subTest(ids=ids), self.assertRaises(RuntimeError):
                self.merge(ids)
        self.assertFalse(self.output.exists())

    def test_a_symlinked_source_store_is_refused(self):
        area = self.source/AREAS[0];area.mkdir(mode=0o700)
        external = self.root/'external';external.mkdir()
        (area/ID).symlink_to(external, target_is_directory=True)
        with self.assertRaises(RuntimeError):
            self.merge()
        self.assertFalse(self.output.exists())

    def test_parent_path_alias_cannot_publish_inside_the_source_profile(self):
        detour = self.root/'detour';detour.mkdir(mode=0o700)
        self.output = detour/'..'/'source'/'unexpected-output'
        before = update.profile_hash(self.source)
        with self.assertRaises(RuntimeError):
            self.merge()
        self.assertEqual(update.profile_hash(self.source), before)

    def test_wrong_metadata_container_is_refused_before_any_staging(self):
        (self.source/'Secure Preferences').write_text('{"extensions":{"settings":[]}}')
        with self.assertRaises(RuntimeError):
            self.merge()
        self.assertFalse(self.output.exists())


if __name__ == '__main__':
    unittest.main()
