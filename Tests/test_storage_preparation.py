"""Cookie material for a coherent preparation must match its original inputs."""
import importlib.util
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import time
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import taiga_update as update
from update_platform import App
if importlib.util.find_spec('prepare_site_storage'):
    import prepare_site_storage as storage
else:
    storage = None


class StoragePreparationTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(storage, 'Bind and coordinate the complete native store preparation')
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.app = App(self.root/'Development.app', 'app.taiga.browser.dev', 258, 'a'*40,
                       {'verified':False,'features':{'sessionStorageRestore':True}})
        self.source, self.baseline, self.cookies = (self.root/name for name in ('source','baseline','cookies'))
        self.snapshot_time = time.time()
        for folder in (self.source, self.baseline, self.cookies/'Chromium/agent'):
            folder.mkdir(mode=0o700, parents=True)
            with closing(sqlite3.connect(folder/'Cookies')) as db:
                db.execute('CREATE TABLE cookies(name TEXT,value TEXT,encrypted_value BLOB,is_persistent INTEGER,expires_utc INTEGER)')
                db.execute('INSERT INTO cookies VALUES(?,?,?,?,?)', ('owned','',b'v10native-fixture',1,
                    int((self.snapshot_time+86400+11644473600)*1_000_000)))
                db.commit()
        update.write_json(self.cookies/'storage-version.json', {'service':f'TAIGA {self.app.bundle} Storage v2 {self.app.digest}'})
        self.receipt = {'version':1,'application':self.app.identity(),'profile':'agent',
                        'sourceCookieFiles':storage.cookie_files(self.source),'baselineCookieFiles':storage.cookie_files(self.baseline),
                        'cookieDatabaseFiles':storage.cookie_files(self.cookies/'Chromium/agent'),
                        'nativeReadback':{'verified':True,'sourceCookies':1,'baselineCookies':1,
                                          'retainedDestinationOnly':0,'cookies':1,'snapshotTimeUnix':self.snapshot_time}}

    def validate(self):
        return storage.validate_cookie_receipt(self.app,self.source,self.baseline,self.cookies,'agent',self.receipt)

    def test_a_matching_native_cookie_generation_is_accepted_without_changing_it(self):
        before = update.profile_hash(self.cookies)
        self.validate()
        self.assertEqual(update.profile_hash(self.cookies), before)

    def test_validation_does_not_update_the_original_wal_shared_memory(self):
        writer = self.enterContext(closing(sqlite3.connect(self.source/'Cookies')))
        writer.execute('PRAGMA journal_mode=WAL')
        writer.execute('UPDATE cookies SET encrypted_value=?', (b'v10committed-in-wal',))
        writer.commit()
        self.receipt['sourceCookieFiles'] = storage.cookie_files(self.source)
        before = update.profile_hash(self.source)
        self.validate()
        self.assertEqual(update.profile_hash(self.source), before)

    def test_a_changed_source_cookie_database_is_refused(self):
        (self.source/'Cookies-wal').write_bytes(b'new committed source rows')
        with self.assertRaisesRegex(RuntimeError, 'source cookie'):
            self.validate()

    def test_a_changed_destination_cookie_database_is_refused(self):
        (self.baseline/'Cookies-wal').write_bytes(b'new destination rows')
        with self.assertRaisesRegex(RuntimeError, 'baseline cookie'):
            self.validate()

    def test_another_native_encryption_owner_is_refused(self):
        update.write_json(self.cookies/'storage-version.json', {'service':'different signed app'})
        with self.assertRaisesRegex(RuntimeError, 'different signed'):
            self.validate()

    def test_changed_encrypted_preparation_is_refused(self):
        with closing(sqlite3.connect(self.cookies/'Chromium/agent/Cookies')) as db:
            db.execute('UPDATE cookies SET encrypted_value=?', (b'changed',))
            db.commit()
        with self.assertRaisesRegex(RuntimeError, 'encrypted cookie'):
            self.validate()

    def test_an_inconsistent_union_count_is_refused(self):
        self.receipt['nativeReadback']['retainedDestinationOnly'] = 1
        with self.assertRaisesRegex(RuntimeError, 'native cookie readback'):
            self.validate()

    def test_a_receipt_for_another_profile_is_refused(self):
        self.receipt['profile'] = 'personal'
        with self.assertRaises(RuntimeError):
            self.validate()

    def test_source_export_must_cover_all_unexpired_native_source_rows(self):
        self.receipt['nativeReadback'].update(sourceCookies=0,retainedDestinationOnly=1)
        with self.assertRaisesRegex(RuntimeError, 'source cookie count'):
            self.validate()

    def test_destination_export_must_cover_all_unexpired_native_baseline_rows(self):
        self.receipt['nativeReadback']['baselineCookies'] = 0
        with self.assertRaisesRegex(RuntimeError, 'baseline cookie count'):
            self.validate()

    def test_modified_prepared_payload_is_refused_before_a_package_is_created(self):
        prepared = self.root/'coordinated';prepared.mkdir(mode=0o700)
        update.copy_profile(self.cookies, prepared/'data')
        transfer = prepared/'session-transfer';transfer.mkdir(mode=0o700)
        (transfer/'owned').write_text('fixture')
        source_session = self.source/'Session_1';source_session.write_bytes(b'owned session fixture')
        state = prepared/'data/owned-state';state.write_text('before')
        update.write_json(prepared/'manifest.json', {
            'version':1,'application':self.app.identity(),'profile':'agent','verifiedPreparation':True,
            'baselineData':str(self.baseline),'baselineHash':update.profile_hash(self.baseline, update.VOLATILE),
            'preparedHash':update.profile_hash(prepared/'data', update.VOLATILE),'sessionHash':update.profile_hash(transfer),
            'source':str(self.source),'sourceSession':str(source_session),'faviconCache':None,
            'sourceInputs':storage.source_inputs(self.source, source_session, None),'helpers':{},
        })
        state.write_text('changed after preparation')
        package = self.root/'must-not-publish'
        with patch.object(storage.mac, 'inspect_app', return_value=self.app), patch.object(storage.update, 'profile_root', return_value=self.baseline):
            with self.assertRaisesRegex(RuntimeError, 'bound preparation'):
                storage.package(self.app.path, prepared, package)
        self.assertFalse(package.exists())


if __name__ == '__main__':
    unittest.main()
