"""A disposable native cookie preparation must preserve its cold destination."""
from contextlib import closing
import importlib.util
import json
from pathlib import Path
import plistlib
import shlex
import sqlite3
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import taiga_update as update
from update_platform import App
if importlib.util.find_spec('prepare_cookie_profile'):
    import prepare_cookie_profile as cookies
else:
    cookies = None


class CookieProfileTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(cookies, 'Prepare native cookies through a separate same-owner profile')
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.app = App(self.root/'TAIGA.app', 'app.taiga.browser.dev', 258, 'a'*40, {})
        self.baseline = self.root/'baseline';self.baseline.mkdir(mode=0o700)
        self.native = self.baseline/'Chromium/work';self.native.mkdir(parents=True, mode=0o700)
        update.write_json(self.baseline/'storage-version.json', {
            'service':f'TAIGA {self.app.bundle} Storage v2 {self.app.digest}'})
        (self.baseline/'private-unrelated-state').write_text('must stay out of the cookie clone')
        update.write_json(self.baseline/'session-work.json', {
            'tabs':[{'id':'user-tab','url':'https://private.invalid/keep','title':'Private','pinned':True}],
            'selected':'user-tab'})
        self.db = self.enterContext(closing(sqlite3.connect(self.native/'Cookies')))
        self.db.execute('PRAGMA journal_mode=WAL')
        self.db.execute('CREATE TABLE cookies(name TEXT,value TEXT,encrypted_value BLOB)')
        self.db.commit()

    def test_clone_contains_committed_wal_rows_without_opening_saved_websites(self):
        self.db.execute('INSERT INTO cookies VALUES(?,?,?)', ('owned','',b'v10opaque'))
        self.db.commit()
        before = update.profile_hash(self.baseline)
        destination = self.root/'clone'
        cookies.clone_cookie_data(self.app, self.baseline, 'work', destination)
        with closing(sqlite3.connect(destination/'Chromium/work/Cookies')) as db:
            self.assertEqual(db.execute('SELECT * FROM cookies').fetchall(), [('owned','',b'v10opaque')])
        self.assertFalse((destination/'private-unrelated-state').exists())
        for profile in ('personal','work','agent'):
            saved = json.loads((destination/f'session-{profile}.json').read_text())
            self.assertEqual(len(saved['tabs']), 1)
            self.assertEqual(saved['tabs'][0]['url'], 'about:blank#taiga-cookie-preparation')
            self.assertFalse(saved['tabs'][0]['pinned'])
        self.assertEqual(update.profile_hash(self.baseline), before)
        self.assertEqual((destination/'Chromium/work/Cookies').stat().st_mode & 0o777, 0o600)

    def test_a_different_cookie_encryption_owner_is_refused_before_copying(self):
        update.write_json(self.baseline/'storage-version.json', {'service':'another owner'})
        destination = self.root/'clone'
        with self.assertRaisesRegex(RuntimeError, 'different signed'):
            cookies.clone_cookie_data(self.app, self.baseline, 'work', destination)
        self.assertFalse(destination.exists())

    def test_plaintext_cookie_data_is_not_published_as_a_native_clone(self):
        self.db.execute('INSERT INTO cookies VALUES(?,?,?)', ('owned','plaintext',b''));self.db.commit()
        destination = self.root/'clone'
        with self.assertRaisesRegex(RuntimeError, 'encrypted'):
            cookies.clone_cookie_data(self.app, self.baseline, 'work', destination)
        self.assertFalse(destination.exists())

    def test_an_existing_destination_is_not_modified(self):
        destination = self.root/'clone';destination.mkdir(mode=0o700)
        (destination/'keep').write_text('original')
        with self.assertRaises(RuntimeError):
            cookies.clone_cookie_data(self.app, self.baseline, 'work', destination)
        self.assertEqual((destination/'keep').read_text(), 'original')

    def test_the_clone_cannot_be_created_inside_its_original_profile(self):
        destination = self.baseline/'must-not-create'
        with self.assertRaises(RuntimeError):
            cookies.clone_cookie_data(self.app, self.baseline, 'work', destination)
        self.assertFalse(destination.exists())

    def test_main_launch_requires_isolated_appkit_support_before_starting_a_process(self):
        binary=self.app.executable
        binary.parent.mkdir(mode=0o700,parents=True)
        marker=self.root/'unexpected-child'
        binary.write_text('#!/bin/sh\ntouch '+shlex.quote(str(marker))+'\nexit 0\n');binary.chmod(0o700)
        (self.app.path/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'app.taiga.browser'}))
        main=App(self.app.path,'app.taiga.browser',258,self.app.digest,{})
        with self.assertRaisesRegex(RuntimeError,'isolated AppKit'):
            with cookies.native_cookie_profile(main,self.root,'personal'):
                self.fail('An older personal bundle cannot run a maintenance window')
        self.assertFalse(marker.exists())


if __name__ == '__main__':
    unittest.main()
