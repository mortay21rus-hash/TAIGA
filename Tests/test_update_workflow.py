"""Regression coverage for destructive update boundaries using disposable profiles."""
import json
import os
import shutil
from contextlib import closing
from pathlib import Path
import plistlib
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import taiga_update as update

read_cold_state = update.mac.cold_state


class UpdateQuitWarningTests(unittest.TestCase):
    def run_stop(self, warning_before_quit):
        calls = []
        owner = Mock(pid=123, stamp='owned')
        owner.app.build = 467

        def command(action, arguments, **_):
            calls.append(action)
            if action == 'cdp':
                self.assertEqual(arguments, {'method': 'TAIGA.beforeUnload', 'params': {'operation': 'status'}})
                return {'open': warning_before_quit or 'quit' in calls}
            if action == 'authorize_update':
                return {'id': 'owned', 'status': 'authorized', 'code': 0}
            if action == 'downloads':
                return []
            if action == 'quit':
                return {'requested': True}
            self.fail(f'Unexpected command {action}')

        owner.control.command.side_effect = command
        owner.status.return_value = {'profile': 'agent'}
        with (patch.object(update.mac, 'live_state', return_value={'profile': 'agent'}),
              patch.object(update.mac, 'process_stamp', return_value=owner.stamp)):
            with self.assertRaisesRegex(RuntimeError, 'unsaved page warning'):
                update.mac.stop_owner(owner, Path('Candidate.app'), 1)
        return calls

    def test_existing_warning_defers_before_authorization(self):
        self.assertEqual(self.run_stop(warning_before_quit=True), ['cdp'])

    def test_warning_during_normal_quit_defers_without_a_response_to_the_sheet(self):
        self.assertEqual(self.run_stop(warning_before_quit=False),
                         ['cdp', 'authorize_update', 'downloads', 'quit', 'cdp'])

    def test_listener_closing_during_quit_does_not_defer_a_successful_exit(self):
        owner = Mock(pid=123, stamp='owned')
        owner.app.build = 467
        owner.control.command.side_effect = ConnectionResetError()
        with patch.object(update.mac, 'process_stamp', side_effect=[owner.stamp, '']):
            update.mac.wait_for_owner_exit(owner, 1)


class DownloadCheckpointTests(unittest.TestCase):
    def test_removed_download_stays_out_of_cold_checkpoint(self):
        retained = dict(id='retained', name='image.png', path='/fixture/image.png',
                        complete=True, cancelled=False, percent=100)
        removed = dict(id='removed', name='', path='', complete=True, cancelled=False,
                       percent=-1, removedFromList=True)
        self.assertEqual(update.mac.download_snapshot([removed, retained], from_disk=True),
                         update.mac.download_snapshot([retained]))


class SettingsUpgradeCheckpointTests(unittest.TestCase):
    def test_known_defaults_can_be_added_without_changing_legacy_choices(self):
        old = dict(sidebar=True, theme='dark', wallpaper='/owned/photo.jpg', shade=.3,
                   showBookmarks=True, sleepMinutes=30, autoTranslate=False)
        added = dict(restoreSession=True, homePage='https://ya.ru/', showHomeButton=False, searchEngine='yandex')
        self.assertEqual(update.added_settings_defaults(old, dict(old, **added)), sorted(added))
        for change in [{'theme': 'light'}, {'restoreSession': False}, {'searchEngine': 'google'},
                       {'showHomeButton': 0}, {'unexpected': True}]:
            with self.subTest(change=change):
                self.assertIsNone(update.added_settings_defaults(old, dict(old, **added) | change))
        self.assertIsNone(update.added_settings_defaults({'theme': 'dark'}, {'theme': 'dark', **added}))
        self.assertEqual(update.added_settings_defaults(dict(old, **added), dict(old, **added, localSuggestions=True)), ['localSuggestions'])
        self.assertIsNone(update.added_settings_defaults(dict(old, **added), dict(old, **added, localSuggestions=False)))
        previous = dict(old, **added, localSuggestions=False)
        current = dict(previous, tabWrapMode='expand', blurPanels=False)
        self.assertEqual(update.added_settings_defaults(previous, current), ['blurPanels', 'tabWrapMode'])
        for change in [{'theme': 'light'}, {'localSuggestions': 0}, {'tabWrapMode': 'compact'}, {'blurPanels': True}, {'blurPanels': 0}, {'unexpected': 1}]:
            self.assertIsNone(update.added_settings_defaults(previous, current | change))


        customized = dict(current, tabWrapMode='compact', blurPanels=True)
        clock = dict(font='system', weight='thin', width=100, transparency=0, glass=50)
        updated = dict(customized, clock=clock)
        self.assertEqual(update.added_settings_defaults(customized, updated), ['clock'])
        self.assertEqual(update.added_settings_defaults(previous, dict(current, clock=clock)),
                         ['blurPanels', 'clock', 'tabWrapMode'])
        defaults = dict(startPageFrost=35, clockUsesPageFrost=True, wallpaperPreset='automatic', wallpaperSeason='automatic')
        chosen = dict(updated, clock=dict(clock, font='rounded', weight='bold', glass=100))
        self.assertEqual(update.added_settings_defaults(chosen, chosen | defaults), sorted(defaults))
        for change in [dict(startPageFrost=0), dict(clockUsesPageFrost=1), dict(wallpaperSeason='summer'),
                       dict(wallpaperPreset='night'), dict(clock=clock), dict(wallpaper='')]:
            self.assertIsNone(update.added_settings_defaults(chosen, chosen | defaults | change))
        for change in [{'clock': dict(clock, transparency=False)}, {'clock': dict(clock, width=145)},
                       {'clock': {}}, {'blurPanels': False}, {'tabWrapMode': 'expand'}]:
            self.assertIsNone(update.added_settings_defaults(customized, updated | change))


class SavedShortcutCheckpointTests(unittest.TestCase):
    def test_cold_checkpoint_uses_the_final_order_and_icon_flags(self):
        data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        defaults = data / 'defaults.plist'
        defaults.write_bytes(plistlib.dumps({'TAIGA.profile': 'agent'}))
        tab = dict(id='t1', url='taiga://newtab', pinned=False)
        (data / 'session-agent.json').write_text(json.dumps(dict(tabs=[tab], selected=tab['id'])))
        original = dict(id='first', title='First', url='https://first.test/', pinned=True)
        extra = dict(id='extra', title='Extra', url='https://extra.test/', pinned=False)
        tiles = data / 'start-tiles-agent.json'
        tiles.write_text(json.dumps([{**extra, 'favicon': 'aW1hZ2U='}, original]))
        live = dict(profile='agent', startTiles={'customized': True, 'tiles': [original]},
                    siteZoom={'defaultLevel': 0, 'entries': []})

        actual = update.mac.cold_state(data, defaults, live, 'app.taiga.browser.dev')
        self.assertEqual(actual['startTiles'], {
            'customized': True,
            'tiles': [{**extra, 'hasFavicon': True}, {**original, 'hasFavicon': False}],
        })
        self.assertEqual(actual['siteZoom'], live['siteZoom'])
        tiles.unlink()
        with self.assertRaisesRegex(RuntimeError, 'shortcuts is missing'):
            update.mac.cold_state(data, defaults, live, 'app.taiga.browser.dev')

    def test_dedicated_agent_checkpoint_uses_its_only_profile(self):
        data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        defaults = data / 'defaults.plist'
        tab = dict(id='agent-tab', url='taiga://newtab', pinned=False)
        (data / 'session-agent.json').write_text(json.dumps(dict(tabs=[tab], selected=tab['id'])))
        bundle = 'app.taiga.browser.agent'

        for preferences in ({}, {'TAIGA.profile': 'personal'}):
            with self.subTest(preferences=preferences):
                defaults.write_bytes(plistlib.dumps(preferences))
                for live in ({}, {'profile': 'agent'}):
                    actual = update.mac.cold_state(data, defaults, live, bundle)
                    self.assertEqual(actual.pop('downloads')['count'], 0)
                    self.assertEqual(actual, dict(profile='agent', tabs=[tab], selected=tab['id']))

        with self.assertRaisesRegex(RuntimeError, 'Downloads are missing'):
            update.mac.cold_state(data, defaults, {'_downloadIDs': {'lost'}}, bundle)
        with self.assertRaisesRegex(RuntimeError, 'Saved profile differs'):
            update.mac.cold_state(data, defaults, {'profile': 'personal'}, bundle)


class UpdateWorkflowTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.data = root / 'profile'
        self.data.mkdir(mode=0o700)
        self.lock = self.data / '.instance.lock'
        self.lock.touch(mode=0o600)
        self.inode = self.lock.stat().st_ino
        self.profile_file = self.data / 'session-agent.json'
        self.profile_file.write_text('old profile')
        self.app = root / 'TAIGA.app'
        self.candidate = root / 'Candidate.app'
        self.backups = root / 'backups'
        self.bundle = 'app.taiga.browser.dev'
        self.make_app(self.app, 147)
        self.make_app(self.candidate, 149)
        self.storage = self.data / 'storage-version.json'
        update.write_json(self.storage, {'service': self.service(self.inspect(self.app))})
        self.owner = object()
        self.quits = 0
        self.defaults = {'TAIGA.profile': 'agent'}
        self.enterContext(patch.object(update.mac, 'inspect_app', side_effect=self.inspect))
        self.enterContext(patch.object(update.mac, 'data_directory', return_value=self.data))
        self.enterContext(patch.object(update.mac, 'running_owner', return_value=self.owner))
        self.enterContext(patch.object(update.mac, 'stop_owner', side_effect=self.stop))
        self.enterContext(patch.object(update.mac, 'require_stopped'))
        self.enterContext(patch.object(update.mac, 'lsof_pids', return_value=set()))
        self.enterContext(patch.object(update.mac, 'export_defaults', side_effect=self.export_defaults))
        self.enterContext(patch.object(update.mac, 'import_defaults', side_effect=self.import_defaults))
        self.enterContext(patch.object(update.mac, 'cold_state', side_effect=lambda data, *_: {
            'fixture': (data / self.profile_file.name).read_text()
        }))

    def make_app(self, path, build, bundle=None):
        path.mkdir()
        (path / 'fixture.json').write_text(json.dumps({'build': build, 'bundle': bundle or self.bundle}))

    def inspect(self, path):
        value = json.loads((path / 'fixture.json').read_text())
        engine = {'chromiumVersion': '156.0.8078.80', 'features': value.get('features', {}), 'proprietaryCodecs': True}
        if 'verified' in value:
            engine['verified'] = value['verified']
        return update.mac.App(path, value['bundle'], value['build'], f'{value["build"]:040x}', engine)

    def service(self, app):
        return f'TAIGA {app.bundle} Storage v2 {app.digest}'

    def stop(self, owner, candidate, timeout):
        self.quits += 1
        update.write_json(self.storage, {'service': self.service(self.inspect(candidate))})
        return {}

    def export_defaults(self, _, path):
        path.write_bytes(plistlib.dumps(self.defaults))

    def import_defaults(self, _, path):
        self.defaults = plistlib.loads(path.read_bytes())

    def install(self):
        return update.install(self.app, self.candidate, self.backups, 2)

    def test_verified_update_prunes_duplicate_app_stage_but_keeps_rollback(self):
        journal = self.install()
        txn = update.Transaction.load(journal)
        self.assertTrue((txn.stage / 'displaced.app').is_dir())
        live = {'fixture': 'old profile', 'profile': 'agent', 'tabs': [], 'extensions': []}
        with patch.object(update.mac, 'live_state', return_value=live):
            update.verify(journal)
        self.assertFalse(txn.stage.exists(), 'Verified updates leave a hidden duplicate app')
        self.assertTrue((txn.folder / 'previous.app').is_dir())
        self.assertEqual((txn.folder / 'profile' / self.profile_file.name).read_text(), 'old profile')

    def test_app_stage_prune_requires_verified_normal_update(self):
        txn = update.Transaction.load(self.install())
        for phase in ['installed', 'prepared', 'recovered_verified']:
            with self.subTest(phase=phase):
                txn.record['phase'] = phase
                self.assertFalse(update.prune_verified_stage(txn))
                self.assertTrue(txn.stage.exists())

    def test_app_stage_prune_requires_both_matching_signed_copies(self):
        txn = update.Transaction.load(self.install())
        txn.record['phase'] = 'verified'
        for app in [txn.folder / 'previous.app', txn.stage / 'displaced.app']:
            with self.subTest(app=app.name):
                path = app / 'fixture.json'
                original = path.read_bytes()
                value = json.loads(original)
                value['build'] = 146
                path.write_text(json.dumps(value))
                try:
                    self.assertFalse(update.prune_verified_stage(txn))
                    self.assertTrue(txn.stage.exists())
                finally:
                    path.write_bytes(original)

    def test_app_stage_prune_keeps_unknown_work(self):
        txn = update.Transaction.load(self.install())
        txn.record['phase'] = 'verified'
        note = txn.stage / 'diagnostic.txt'
        note.write_text('Unfinished diagnostic')
        self.assertFalse(update.prune_verified_stage(txn))
        self.assertEqual(note.read_text(), 'Unfinished diagnostic')

    def test_app_stage_prune_does_not_follow_a_directory_link(self):
        txn = update.Transaction.load(self.install())
        txn.record['phase'] = 'verified'
        original = txn.stage.with_name('retained-directory')
        txn.stage.rename(original)
        txn.stage.symlink_to(original, target_is_directory=True)
        self.assertFalse(update.prune_verified_stage(txn))
        self.assertTrue((original / 'displaced.app').is_dir())
        txn.stage.unlink()
        original.rename(txn.stage)
        displaced = txn.stage / 'displaced.app'
        retained = txn.stage.with_name('retained.app')
        displaced.rename(retained)
        displaced.symlink_to(retained, target_is_directory=True)
        self.assertFalse(update.prune_verified_stage(txn))
        self.assertTrue(retained.is_dir())

    def test_app_stage_prune_keeps_running_software(self):
        txn = update.Transaction.load(self.install())
        txn.record['phase'] = 'verified'
        with patch.object(update.mac, 'require_stopped', side_effect=RuntimeError('Running')):
            self.assertFalse(update.prune_verified_stage(txn))
        self.assertTrue(txn.stage.exists())

    def test_app_stage_prune_keeps_files_open_by_another_process(self):
        txn = update.Transaction.load(self.install())
        txn.record['phase'] = 'verified'
        with patch.object(update.mac, 'lsof_pids', return_value={1234}):
            self.assertFalse(update.prune_verified_stage(txn))
        self.assertTrue(txn.stage.exists())

    def test_app_stage_prune_is_idempotent(self):
        txn = update.Transaction.load(self.install())
        txn.record['phase'] = 'verified'
        self.assertTrue(update.prune_verified_stage(txn))
        self.assertFalse(update.prune_verified_stage(txn))
        self.assertTrue((txn.folder / 'previous.app').exists())

    def site_package(self, with_wal=False):
        import site_storage_transaction as site
        prepared = self.data.parent / 'prepared-profile'
        prepared.mkdir(mode=0o700)
        (prepared / '.instance.lock').touch(mode=0o600)
        service = f'TAIGA {self.bundle} Storage v2 {self.inspect(self.app).digest}'
        for root, value in ((self.data, b'v10old-cookie'), (prepared, b'v10new-cookie')):
            update.write_json(root / 'storage-version.json', {'service': service})
            folder = root / 'Chromium/agent'
            folder.mkdir(parents=True)
            with closing(sqlite3.connect(folder / 'Cookies')) as db:
                db.execute('CREATE TABLE cookies(name TEXT,value TEXT,encrypted_value BLOB)')
                db.execute('INSERT INTO cookies VALUES(?,?,?)', ('fixture', '', value))
                db.commit()
            (folder / 'IndexedDB').mkdir()
            (folder / 'IndexedDB/fixture').write_bytes(value)
        other = self.data / 'Chromium/Default'
        other.mkdir()
        (other / 'retained').write_text('other profile')
        package = self.data.parent / 'site-package'
        if with_wal:
            writer = self.enterContext(closing(sqlite3.connect(prepared / 'Chromium/agent/Cookies')))
            writer.execute('PRAGMA journal_mode=WAL')
            writer.execute('INSERT INTO cookies VALUES(?,?,?)', ('from-wal', '', b'v10wal'))
            writer.commit()
        site.prepare(self.app, prepared, 'agent', package)
        return site, package

    def test_site_storage_install_preserves_native_state_and_other_profiles(self):
        site, package = self.site_package()
        journal = site.install(self.app, package, self.backups)
        self.assertEqual(self.profile_file.read_text(), 'old profile')
        self.assertEqual((self.data / 'Chromium/Default/retained').read_text(), 'other profile')
        self.assertEqual((self.data / 'Chromium/agent/IndexedDB/fixture').read_bytes(), b'v10new-cookie')
        self.assertEqual((journal.parent / 'profile/Chromium/agent/IndexedDB/fixture').read_bytes(), b'v10old-cookie')
        self.assertEqual(self.inspect(self.app).build, 147)
        self.assertEqual(self.lock.stat().st_ino, self.inode)
        self.assertEqual(self.lock.read_bytes(), b'')

    def test_site_storage_transacts_extension_local_and_sync_areas_with_rollback(self):
        site, _ = self.site_package()
        prepared = self.data.parent/'prepared-profile'
        areas = ('Local Extension Settings', 'Sync Extension Settings')
        for root, value in ((self.data, 'previous'), (prepared, 'incoming')):
            for area in areas:
                folder = root/'Chromium/agent'/area
                (folder/('a'*32)).mkdir(parents=True)
                (folder/('a'*32)/'choice').write_text(value)
                (folder/('b'*32)).mkdir()
                (folder/('b'*32)/'retained').write_text('independent destination')
        package = self.data.parent/'extension-package'
        site.prepare(self.app, prepared, 'agent', package)
        record = json.loads((package/'manifest.json').read_text())
        self.assertTrue(set(areas) <= set(record['components']), 'Extension settings must participate in the durable transaction')
        journal = site.install(self.app, package, self.backups)
        for area in areas:
            self.assertEqual((self.data/'Chromium/agent'/area/('a'*32)/'choice').read_text(), 'incoming')
            self.assertEqual((self.data/'Chromium/agent'/area/('b'*32)/'retained').read_text(), 'independent destination')
        site.rollback(journal, self.backups)
        for area in areas:
            self.assertEqual((self.data/'Chromium/agent'/area/('a'*32)/'choice').read_text(), 'previous')
            self.assertEqual((self.data/'Chromium/agent'/area/('b'*32)/'retained').read_text(), 'independent destination')
        self.assertEqual(self.lock.read_bytes(), b'')

    def test_site_storage_rejects_stale_destination_before_transaction(self):
        site, package = self.site_package()
        self.profile_file.write_text('newer user session')
        with self.assertRaisesRegex(RuntimeError, 'changed'):
            site.install(self.app, package, self.backups)
        self.assertFalse(self.backups.exists())
        self.assertEqual(self.lock.read_bytes(), b'')

    def test_site_storage_packaging_rejects_a_changed_preparation_baseline(self):
        site, _ = self.site_package()
        expected = update.profile_hash(self.data, update.VOLATILE)
        self.profile_file.write_text('newer user state before the package lock')
        package = self.data.parent/'bound-package'
        with self.assertRaisesRegex(RuntimeError, 'baseline'):
            site.prepare(self.app, self.data.parent/'prepared-profile', 'agent', package, expected_baseline=expected)
        self.assertFalse(package.exists())
        self.assertEqual(self.profile_file.read_text(), 'newer user state before the package lock')

    def test_site_storage_rejects_changed_package_before_transaction(self):
        site, package = self.site_package()
        (package / 'data/IndexedDB/fixture').write_bytes(b'changed')
        with self.assertRaisesRegex(RuntimeError, 'integrity'):
            site.install(self.app, package, self.backups)
        self.assertFalse(self.backups.exists())

    def test_site_storage_package_includes_committed_cookie_wal(self):
        _, package = self.site_package(with_wal=True)
        with closing(sqlite3.connect(package / 'data/Cookies')) as db:
            self.assertEqual(db.execute('SELECT count(*) FROM cookies').fetchone()[0], 2)
        self.assertFalse((package / 'data/Cookies-wal').exists())

    def test_site_storage_rejects_a_package_for_another_key_owner(self):
        site, package = self.site_package()
        manifest = package / 'manifest.json'
        record = json.loads(manifest.read_text())
        record['application']['digest'] = '0' * 40
        update.write_json(manifest, record)
        with self.assertRaisesRegex(RuntimeError, 'identity'):
            site.install(self.app, package, self.backups)
        self.assertFalse(self.backups.exists())

    def test_site_storage_requires_the_prepared_profiles_native_key_owner(self):
        site, _ = self.site_package()
        prepared = self.data.parent / 'prepared-profile'
        update.write_json(prepared / 'storage-version.json', {'service': 'another application'})
        package = self.data.parent / 'wrong-key-package'
        with self.assertRaisesRegex(RuntimeError, 'different signed'):
            site.prepare(self.app, prepared, 'agent', package)
        self.assertFalse(package.exists())
        self.assertEqual(self.profile_file.read_text(), 'old profile')

    def test_site_storage_dedicated_agent_rejects_a_personal_profile(self):
        import site_storage_transaction as site
        (self.app / 'fixture.json').write_text('{"build":147,"bundle":"app.taiga.browser.agent"}')
        package = self.data.parent / 'wrong-profile-package'
        with self.assertRaisesRegex(RuntimeError, 'only supports'):
            site.prepare(self.app, self.data.parent / 'unused', 'personal', package)
        self.assertFalse(package.exists())

    def test_site_storage_rejects_a_symbolic_link_in_the_package(self):
        site, package = self.site_package()
        member = package / 'data/IndexedDB/fixture'
        member.unlink()
        member.symlink_to(self.profile_file)
        with self.assertRaisesRegex(RuntimeError, 'ordinary'):
            site.install(self.app, package, self.backups)
        self.assertFalse(self.backups.exists())

    def test_site_storage_refuses_a_running_browser_before_transaction(self):
        site, package = self.site_package()
        with patch.object(update.mac, 'require_stopped', side_effect=RuntimeError('Browser is running')):
            with self.assertRaisesRegex(RuntimeError, 'running'):
                site.install(self.app, package, self.backups)
        self.assertFalse(self.backups.exists())

    def test_site_storage_damaged_backup_refuses_rollback(self):
        site, package = self.site_package()
        journal = site.install(self.app, package, self.backups)
        (journal.parent / 'profile' / self.profile_file.name).write_text('changed backup')
        with self.assertRaisesRegex(RuntimeError, 'backup'):
            site.rollback(journal, self.backups)
        self.assertEqual((self.data / 'Chromium/agent/IndexedDB/fixture').read_bytes(), b'v10new-cookie')

    def test_site_storage_recovery_handles_an_interrupted_directory_move(self):
        site, package = self.site_package()
        rename = Path.rename

        def interrupt(path, destination):
            if path.name == 'Chromium' and path.parent.name == 'incoming':
                raise KeyboardInterrupt
            return rename(path, destination)

        with patch.object(Path, 'rename', interrupt):
            with self.assertRaises(KeyboardInterrupt):
                site.install(self.app, package, self.backups)
        self.assertNotEqual(self.lock.read_bytes(), b'')
        journal, = self.backups.glob('*/journal.json')
        update.recover(journal)
        self.assertEqual(self.profile_file.read_text(), 'old profile')
        self.assertEqual((self.data / 'Chromium/agent/IndexedDB/fixture').read_bytes(), b'v10old-cookie')
        self.assertEqual(self.lock.stat().st_ino, self.inode)
        self.assertEqual(self.lock.read_bytes(), b'')

    def test_site_storage_rollback_retains_the_post_import_generation(self):
        site, package = self.site_package()
        journal = site.install(self.app, package, self.backups)
        self.profile_file.write_text('after import')
        restored = site.rollback(journal, self.backups)
        self.assertEqual(self.profile_file.read_text(), 'old profile')
        self.assertEqual((self.data / 'Chromium/agent/IndexedDB/fixture').read_bytes(), b'v10old-cookie')
        self.assertEqual((restored.parent / 'profile' / self.profile_file.name).read_text(), 'after import')
        self.assertEqual(self.lock.stat().st_ino, self.inode)
        self.assertEqual(self.lock.read_bytes(), b'')

    def session_package(self):
        site,_=self.site_package()
        fixture=self.app/'fixture.json'
        value=json.loads(fixture.read_text());value['features']={'sessionStorageRestore':True};value['verified']=False
        fixture.write_text(json.dumps(value))
        helper=self.app/'Contents/Helpers/TAIGA Session Codec';helper.parent.mkdir(parents=True)
        shutil.copy2(os.environ['TAIGA_SESSION_BINDINGS_TOOL'],helper)
        existing={'tabs':[{'id':'retained','url':'https://owned.test/','title':'Target','pinned':False,'favicon':'aWNvbg=='}],'selected':'retained'}
        update.write_json(self.profile_file,existing)
        prepared=self.data.parent/'prepared-profile'
        for root in (self.data,prepared):
            native=root/'Chromium/agent'
            (native/'Session Storage').mkdir()
            (native/'Session Storage/fixture').write_text('previous native session')
            update.write_json(native/'Preferences',{'other':'kept','taiga':{'session_storage_tabs':{'retained':'11111111_2222_3333_4444_555555555555'}}})
        transfer=self.data.parent/'session-transfer';transfer.mkdir(mode=0o700)
        (transfer/'Session Storage').mkdir()
        (transfer/'Session Storage/fixture').write_text('incoming native session')
        imported_id='session-import-'+'a'*64+'-11'
        imported={'tabs':[{'id':imported_id,'url':'https://owned.test/','title':'Source','pinned':True}],'selected':imported_id}
        update.write_json(transfer/'Imported Session.json',imported)
        update.write_json(transfer/'Preferences',{'other':'kept','taiga':{'session_storage_tabs':{'retained':'11111111_2222_3333_4444_555555555555',imported_id:'aaaaaaaa_bbbb_cccc_dddd_eeeeeeeeeeee'}}})
        native=self.data/'Chromium/agent'
        update.write_json(transfer/'manifest.json',{'verified':True,'importedTabs':1,'sourceIdentitySHA256':'a'*64,'sessionSHA256':'b'*64,
            'databaseHash':update.profile_hash(transfer/'Session Storage'),'preferencesHash':update.file_hash(transfer/'Preferences'),
            'baselineDatabaseHash':update.profile_hash(native/'Session Storage'),'baselinePreferencesHash':update.file_hash(native/'Preferences'),
            'importedSessionHash':update.file_hash(transfer/'Imported Session.json')})
        package=self.data.parent/'full-session-package'
        site.prepare(self.app,prepared,'agent',package,session_transfer=transfer)
        return site,package,transfer,imported_id,existing

    @unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
    def test_site_session_install_and_rollback_keep_root_and_native_generations_together(self):
        site,package,_,imported,existing=self.session_package()
        journal=site.install(self.app,package,self.backups)
        saved=json.loads(self.profile_file.read_text())
        self.assertEqual([r['id'] for r in saved['tabs']],['retained',imported])
        self.assertEqual(saved['selected'],'retained')
        self.assertEqual((self.data/'Chromium/agent/Session Storage/fixture').read_text(),'incoming native session')
        restored=site.rollback(journal,self.backups)
        self.assertEqual(json.loads(self.profile_file.read_text()),existing)
        self.assertEqual((self.data/'Chromium/agent/Session Storage/fixture').read_text(),'previous native session')
        self.assertEqual(json.loads((restored.parent/'profile/session-agent.json').read_text())['tabs'][1]['id'],imported)
        self.assertEqual(self.lock.read_bytes(),b'')

    @unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
    def test_site_session_changed_root_package_is_refused_before_transaction(self):
        site,package,_,_,existing=self.session_package()
        update.write_json(package/'root-data/session-agent.json',{'tabs':[]})
        with self.assertRaises(RuntimeError):site.install(self.app,package,self.backups)
        self.assertEqual(json.loads(self.profile_file.read_text()),existing)
        self.assertFalse(self.backups.exists())

    @unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
    def test_site_session_stale_native_baseline_is_refused_before_publication(self):
        site,_,transfer,_,_=self.session_package()
        (self.data/'Chromium/agent/Session Storage/fixture').write_text('newer user state')
        package=self.data.parent/'stale-session-package'
        with self.assertRaisesRegex(RuntimeError,'baseline'):
            site.prepare(self.app,self.data.parent/'prepared-profile','agent',package,session_transfer=transfer)
        self.assertFalse(package.exists())

    @unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
    def test_site_session_root_change_during_composition_is_refused(self):
        site,_,transfer,_,existing=self.session_package()
        package=self.data.parent/'raced-session-package'
        prepare_session=site.session.prepare_session
        newer={**existing,'tabs':[{**existing['tabs'][0],'title':'Newer user state'}]}
        def change_root(*args,**kwargs):
            result=prepare_session(*args,**kwargs)
            update.write_json(self.profile_file,newer)
            return result
        with patch.object(site.session,'prepare_session',side_effect=change_root):
            with self.assertRaisesRegex(RuntimeError,'profile changed'):
                site.prepare(self.app,self.data.parent/'prepared-profile','agent',package,session_transfer=transfer)
        self.assertFalse((package/'manifest.json').exists())
        self.assertEqual(json.loads(self.profile_file.read_text()),newer)

    @unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
    def test_site_session_missing_binding_is_refused_even_with_matching_hashes(self):
        site,package,_,imported,existing=self.session_package()
        prefs=package/'data/Preferences'
        value=json.loads(prefs.read_text());del value['taiga']['session_storage_tabs'][imported]
        update.write_json(prefs,value)
        manifest=package/'manifest.json';record=json.loads(manifest.read_text())
        record['dataHash']=update.profile_hash(package/'data');update.write_json(manifest,record)
        with self.assertRaisesRegex(RuntimeError,'namespaces and saved tabs disagree'):
            site.install(self.app,package,self.backups)
        self.assertEqual(json.loads(self.profile_file.read_text()),existing)
        self.assertFalse(self.backups.exists())

    @unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
    def test_site_session_old_engine_is_refused_before_publication(self):
        site,_,transfer,_,_=self.session_package()
        fixture=self.app/'fixture.json';value=json.loads(fixture.read_text());value['features']={};fixture.write_text(json.dumps(value))
        package=self.data.parent/'old-engine-session-package'
        with self.assertRaisesRegex(RuntimeError,'engine'):
            site.prepare(self.app,self.data.parent/'prepared-profile','agent',package,session_transfer=transfer)
        self.assertFalse(package.exists())

    @unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
    def test_site_session_interruption_after_native_move_restores_the_root_session(self):
        site,package,_,_,existing=self.session_package();rename=Path.rename
        def interrupt(path,destination):
            if path.name=='session-agent.json' and path.parent.name=='incoming':raise KeyboardInterrupt
            return rename(path,destination)
        with patch.object(Path,'rename',interrupt),self.assertRaises(KeyboardInterrupt):site.install(self.app,package,self.backups)
        journal,=self.backups.glob('*/journal.json');update.recover(journal)
        self.assertEqual(json.loads(self.profile_file.read_text()),existing)
        self.assertEqual((self.data/'Chromium/agent/Session Storage/fixture').read_text(),'previous native session')
        self.assertEqual(self.lock.read_bytes(),b'')

    def test_wrong_identity_refuses_before_shutdown(self):
        (self.candidate / 'fixture.json').write_text('{"build":149,"bundle":"app.taiga.browser"}')
        with self.assertRaisesRegex(RuntimeError, 'bundle'):
            self.install()
        self.assertEqual(self.quits, 0)
        self.assertEqual(self.lock.read_bytes(), b'')
        self.assertEqual(self.inspect(self.app).build, 147)

    def test_unverified_engine_refuses_before_shutdown(self):
        for bundle, verified in ((self.app, True), (self.candidate, False)):
            fixture = bundle / 'fixture.json'
            fixture.write_text(json.dumps({**json.loads(fixture.read_text()), 'verified': verified}))
        with self.assertRaisesRegex(RuntimeError, 'verified engine'):
            self.install()
        self.assertEqual(self.quits, 0)
        self.assertEqual(self.lock.read_bytes(), b'')
        self.assertEqual(self.inspect(self.app).build, 147)

    def test_quit_timeout_leaves_app_and_profile_in_place(self):
        def deferred(*args):
            self.stop(*args)
            raise update.mac.UpdateDeferred('quit timed out')

        with patch.object(update.mac, 'stop_owner', side_effect=deferred):
            with self.assertRaisesRegex(RuntimeError, 'quit timed out'):
                self.install()
        journal, = self.backups.glob('*/journal.json')
        txn = update.Transaction.load(journal)
        self.assertEqual(txn.record['phase'], 'deferred')
        self.assertTrue(txn.record['stageRemoved'])
        self.assertFalse(txn.stage.exists())
        self.assertEqual(self.inspect(self.app).build, 147)
        self.assertEqual(self.inspect(self.candidate).build, 149)
        self.assertEqual(self.profile_file.read_text(), 'old profile')
        self.assertEqual(json.loads(self.storage.read_text())['service'], self.service(self.inspect(self.app)))
        self.assertEqual(self.lock.read_bytes(), b'')

    def test_deferred_update_retains_its_stage_while_a_process_uses_it(self):
        with (patch.object(update.mac, 'stop_owner', side_effect=update.mac.UpdateDeferred('unsaved page warning')),
              patch.object(update.mac, 'lsof_pids', return_value={123})):
            with self.assertRaises(update.mac.UpdateDeferred):
                self.install()
        journal, = self.backups.glob('*/journal.json')
        txn = update.Transaction.load(journal)
        self.assertEqual(txn.record['phase'], 'deferred')
        self.assertFalse(txn.record['stageRemoved'])
        self.assertTrue((txn.stage / 'incoming.app').is_dir())

    def test_deferred_rollback_keeps_backup_without_preparing_another_profile(self):
        previous = update.Transaction.load(self.install())
        with (patch.object(update.mac, 'stop_owner', side_effect=update.mac.UpdateDeferred('unsaved page warning')),
              patch.object(update, 'prepare_profile') as prepare):
            with self.assertRaises(update.mac.UpdateDeferred):
                update.rollback(previous.journal, quit_timeout=2)
        prepare.assert_not_called()
        self.assertEqual(self.inspect(self.app).build, 149)
        self.assertEqual(previous.validate_backup().build, 147)
        self.assertEqual(set(self.app.parent.glob('.taiga-update-*')), {previous.stage})

    def test_candidate_inside_profile_is_refused_before_shutdown(self):
        self.candidate = self.candidate.rename(self.data / self.candidate.name)
        with self.assertRaisesRegex(RuntimeError, 'overlap'):
            self.install()
        self.assertEqual(self.quits, 0)
        self.assertFalse(self.backups.exists())

    def test_second_app_rename_failure_restores_the_predecessor(self):
        rename = Path.rename

        def fail_candidate(path, destination):
            if path.name == 'incoming.app' and destination == self.app:
                raise OSError('injected rename failure')
            return rename(path, destination)

        with patch.object(Path, 'rename', fail_candidate):
            with self.assertRaisesRegex(OSError, 'injected rename failure'):
                self.install()
        self.assertEqual(self.inspect(self.app).build, 147)
        self.assertEqual(self.lock.read_bytes(), b'')
        self.assertEqual(self.profile_file.read_text(), 'old profile')
        self.assertEqual(json.loads(self.storage.read_text())['service'], self.service(self.inspect(self.app)))

    def test_interruption_after_app_move_retains_marker_until_recovery(self):
        rename = Path.rename

        def interrupt(path, destination):
            if path.name == 'incoming.app' and destination == self.app:
                raise KeyboardInterrupt
            return rename(path, destination)

        with patch.object(Path, 'rename', interrupt):
            with self.assertRaises(KeyboardInterrupt):
                self.install()
        self.assertFalse(self.app.exists())
        self.assertNotEqual(self.lock.read_bytes(), b'')
        journal, = self.backups.glob('*/journal.json')
        update.recover(journal)
        self.assertEqual(self.inspect(self.app).build, 147)
        self.assertEqual(self.profile_file.read_text(), 'old profile')
        self.assertEqual(json.loads(self.storage.read_text())['service'], self.service(self.inspect(self.app)))
        self.assertEqual(self.lock.stat().st_ino, self.inode)
        self.assertEqual(self.lock.read_bytes(), b'')

    def test_rollback_preserves_the_post_update_generation(self):
        previous = self.inspect(self.app)
        journal = self.install()
        installed = self.inspect(self.app)
        self.assertEqual(installed.build, 149)
        self.assertEqual(json.loads(self.storage.read_text())['service'], self.service(installed))
        self.assertEqual(json.loads((journal.parent / 'profile' / self.storage.name).read_text())['service'],
                         self.service(previous))
        self.profile_file.write_text('new profile')
        self.defaults['fixture'] = 'new default'
        rollback = update.rollback(journal, 2)
        self.assertEqual(self.inspect(self.app).build, 147)
        self.assertEqual(json.loads(self.storage.read_text())['service'], self.service(previous))
        self.assertEqual(self.profile_file.read_text(), 'old profile')
        self.assertEqual(self.defaults, {'TAIGA.profile': 'agent'})
        self.assertEqual((rollback.parent / 'profile' / self.profile_file.name).read_text(), 'new profile')
        self.assertEqual(self.lock.stat().st_ino, self.inode)
        self.assertEqual(self.lock.read_bytes(), b'')

    def test_rollback_rebinds_a_legacy_backup_to_the_restored_signature(self):
        journal = self.install()
        txn = update.Transaction.load(journal)
        legacy = txn.folder / 'profile'
        update.write_json(legacy / self.storage.name, {'service': self.service(self.inspect(self.app))})
        txn.record['backup']['profile'] = update.profile_hash(legacy)
        txn.checkpoint(txn.record['phase'])
        update.rollback(journal, 2)
        self.assertEqual(json.loads(self.storage.read_text())['service'], self.service(self.inspect(self.app)))

    def test_corrupt_backup_is_refused_before_rollback_quit(self):
        journal = self.install()
        (journal.parent / 'profile' / self.profile_file.name).write_text('tampered')
        with self.assertRaisesRegex(RuntimeError, 'backup'):
            update.rollback(journal, 2)
        self.assertEqual(self.quits, 1)
        self.assertEqual(self.inspect(self.app).build, 149)

    def test_verify_requires_restored_download_history(self):
        tab = dict(id='t1', url='taiga://newtab', pinned=False)
        self.profile_file.write_text(json.dumps(dict(tabs=[tab], selected=tab['id'])))
        finished = dict(id='finished', name='received.bin', path='/tmp/received.bin',
                        complete=True, cancelled=False, percent=100, sourceState=1,
                        sourceStartMicroseconds=123456789)
        pending = dict(id='pending', name='partial.bin', path='/tmp/partial.bin.crdownload',
                       complete=False, cancelled=False, percent=37, paused=True,
                       nativeStart='123456')
        (self.data / 'downloads-agent.json').write_text(json.dumps([pending, finished]))
        live = dict(profile='agent', tabs=[tab], selected=tab['id'], extensions=[])
        control = Mock()
        self.owner = Mock(control=control)
        self.owner.status.return_value = {'profile': 'agent'}

        with (patch.object(update.mac, 'cold_state', side_effect=read_cold_state),
              patch.object(update.mac, 'running_owner', return_value=self.owner),
              patch.object(update.mac, 'live_state', return_value=live)):
            journal = self.install()
            control.command.return_value = [finished]
            with self.assertRaisesRegex(RuntimeError, 'download'):
                update.verify(journal)

            restored = dict(pending, paused=False, interrupted=True, resumable=True,
                            engineSession='new session')
            control.command.return_value = [restored, dict(finished, sourceStartMicroseconds=100)]
            with self.assertRaisesRegex(RuntimeError, 'download'):
                update.verify(journal)

            control.command.return_value = [restored, finished]
            self.assertEqual(update.verify(journal)['phase'], 'verified')
