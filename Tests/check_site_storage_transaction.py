"""Exercise website-storage install, rollback and recovery in a disposable native profile."""
import argparse
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import subprocess
import time
from tempfile import TemporaryDirectory
from threading import Thread
from unittest.mock import patch
from uuid import uuid4
from urllib.parse import parse_qs, urlsplit

from check_translation_switch import until
from check_webrtc import native_test_profile
import site_storage_transaction as site
import taiga_update as update
from merge_local_storage import merge, verify_data
from merge_session_storage import merge as merge_session, namespace_for_tab
from check_session_storage_merge import snss
from check_extension_storage_merge import package as extension_package
from merge_extension_storage import AREAS as EXTENSION_AREAS, merge as merge_extension_settings
import prepare_site_storage as coordinator
import prepare_cookie_profile as cookie_profile


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        parsed = urlsplit(self.path)
        if parsed.path == '/transaction-worker.js':
            value = parse_qs(parsed.query)['value'][0]
            page = ("self.addEventListener('install',e=>e.waitUntil(self.skipWaiting()));" +
                    "self.addEventListener('activate',e=>e.waitUntil(self.clients.claim()));" +
                    "self.addEventListener('fetch',e=>{if(new URL(e.request.url).pathname==='/transaction-worker-probe')" +
                    "e.respondWith(new Response(" + json.dumps(value) + "));});").encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/javascript')
            self.end_headers()
            self.wfile.write(page)
            return
        page = b'<!doctype html><title>TAIGA storage transaction</title><p>Owned local fixture.</p>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(page)))
        self.end_headers()
        self.wfile.write(page)


def exercise(app, base, work, merge_tool=None, bindings_tool=None, session_tool=None, extension_tool=None, file_system_tool=None):
    profiles = []
    suite = 'app.taiga.qa.storage.' + uuid4().hex
    backups = work / 'backups'
    prepared = work / 'prepared'
    package = work / 'package'
    merge_proof = None
    persisted_merge = None
    session_proof = None
    extension_proof = None
    coordinator_counts = None
    incoming_cookies = None
    identity = '/owned/combined-storage/Sessions/Session_1'
    imported_id = 'session-import-' + hashlib.sha256(identity.encode()).hexdigest() + '-11'

    def defaults_export(_bundle, path):
        subprocess.run(['defaults', 'export', suite, str(path)], check=True, capture_output=True)

    def defaults_import(_bundle, path):
        subprocess.run(['defaults', 'import', suite, str(path)], check=True, capture_output=True)

    try:
        with native_test_profile(app, prepare_profile=profiles.append, defaults_suite=suite) as (command, restart):
            data, = profiles
            tab = command('open', {'url': base})['id']

            def evaluate(expression):
                return command('evaluate', {'tab': tab, 'expression': expression})

            extension_tabs = {}
            if extension_tool:
                for label in ('selected', 'independent'):
                    folder = work / (label + '-extension')
                    identifier = extension_package(folder)
                    reply = command('cdp', {'tab':tab, 'method':'Extensions.loadUnpacked', 'params':{'path':str(folder)}})
                    assert reply['id'] == identifier
                    extension_tabs[label] = (identifier, command('open', {'url':f'chrome-extension://{identifier}/view.html'})['id'])
                command('activate', {'tab':tab})

            def extension_evaluate(label, expression):
                return command('evaluate', {'tab':extension_tabs[label][1], 'expression':expression})

            def extension_ready():
                for label in extension_tabs:
                    until(lambda:extension_evaluate(label, 'document.title') == 'TAIGA owned extension storage',
                          'The transaction extension fixture did not load')

            def ready():
                until(lambda: evaluate('document.title') == 'TAIGA storage transaction', 'Local fixture did not load')

            def seed(value):
                ready()
                literal = json.dumps(value)
                extension_ready()
                for label in extension_tabs:
                    assert extension_evaluate(label, '''(async () => {
                      await chrome.storage.local.set({choice:VALUE});
                      await chrome.storage.sync.set({choice:VALUE});return true;
                    })()'''.replace('VALUE', literal))
                script = '''(async () => {
                  sessionStorage.setItem('taiga-transaction', VALUE);
                  localStorage.setItem('taiga-transaction', VALUE);
                  const db = await new Promise((resolve, reject) => {
                    const open = indexedDB.open('taiga-transaction', 1);
                    open.onupgradeneeded = () => open.result.createObjectStore('records');
                    open.onsuccess = () => resolve(open.result);
                    open.onerror = reject;
                  });
                  await new Promise((resolve, reject) => {
                    const transaction = db.transaction('records', 'readwrite');
                    transaction.objectStore('records').put({value: VALUE, bytes: new Uint8Array([1,2,3])}, 'record');
                    transaction.oncomplete = resolve;
                    transaction.onerror = reject;
                  });
                  db.close();
                  const call = action => new Promise((ok,fail) => action(ok,fail));
                  const fs = await call((ok,fail) => webkitRequestFileSystem(TEMPORARY,1024*1024,ok,fail));
                  const entry = await call((ok,fail) => fs.root.getFile('transaction.txt',{create:true},ok,fail));
                  const writer = await call((ok,fail) => entry.createWriter(ok,fail));
                  await new Promise((ok,fail) => {
                    writer.onwriteend=ok; writer.onerror=fail; writer.write(new Blob([VALUE]));
                  });
                  await navigator.serviceWorker.register('/transaction-worker.js?value='+VALUE);
                  await navigator.serviceWorker.ready;
                  for(let i=0;i<80;i++) {
                    if(navigator.serviceWorker.controller?.scriptURL.includes('value='+VALUE)) break;
                    await new Promise(r=>setTimeout(r,100));
                  }
                  if(!navigator.serviceWorker.controller?.scriptURL.includes('value='+VALUE)) throw new Error('WorkerNotActivated');
                  await (await caches.open('transaction-cache')).put('/cached-transaction',new Response(VALUE));
                  return true;
                })()'''.replace('VALUE', literal)
                assert evaluate(script)
                reply = command('cdp', {'tab': tab, 'method': 'Network.setCookie', 'params': {
                    'url': base, 'name': 'taiga_transaction', 'value': value, 'httpOnly': True,
                    'expires': 2000000000,
                }})
                assert reply['success']

            def verify(value):
                ready()
                extension_ready()
                for label, expected in (('selected', value), ('independent', 'previous')):
                    if label not in extension_tabs:continue
                    assert extension_evaluate(label, '''(async () => [
                        (await chrome.storage.local.get('choice')).choice,
                        (await chrome.storage.sync.get('choice')).choice])()''') == [expected, expected], 'Extension transaction generation mismatch'
                assert evaluate("localStorage.getItem('taiga-transaction')") == value
                record = evaluate('''(async () => {
                  const db = await new Promise(resolve => {
                    const open = indexedDB.open('taiga-transaction', 1);
                    open.onsuccess = () => resolve(open.result);
                  });
                  try { return await new Promise(resolve => {
                    const request = db.transaction('records').objectStore('records').get('record');
                    request.onsuccess = () => resolve({value: request.result.value, bytes: [...request.result.bytes]});
                  }); } finally { db.close(); }
                })()''')
                assert record == {'value': value, 'bytes': [1, 2, 3]}
                stored_file = evaluate('''(async () => {
                  const call = action => new Promise((ok,fail) => action(ok,fail));
                  const fs = await call((ok,fail) => webkitRequestFileSystem(TEMPORARY,1024*1024,ok,fail));
                  const entry = await call((ok,fail) => fs.root.getFile('transaction.txt',{},ok,fail));
                  const file = await call((ok,fail) => entry.file(ok,fail));
                  return await file.text();
                })()''')
                assert stored_file == value, 'Native sandbox file was not transferred'
                worker = evaluate('''(async () => {
                  await navigator.serviceWorker.ready;
                  for(let i=0;i<80 && !navigator.serviceWorker.controller;i++) await new Promise(r=>setTimeout(r,100));
                  const cached = await (await caches.open('transaction-cache')).match('/cached-transaction');
                  return {worker:await (await fetch('/transaction-worker-probe')).text(),cache:await cached?.text()};
                })()''')
                assert worker == {'worker':value, 'cache':value}, 'Native worker and offline cache were not transferred'
                cookies = command('cdp', {'tab': tab, 'method': 'Storage.getCookies'})['cookies']
                cookie, = [row for row in cookies if row['name'] == 'taiga_transaction']
                assert cookie['value'] == value and cookie['httpOnly']
                if file_system_tool:
                    retained, = [row for row in cookies if row['name'] == 'taiga_owned_independent']
                    assert retained['value'] == 'retained'
                assert command('geometry', {})['keychainUIBlocked']

            seed('incoming')
            if file_system_tool:
                incoming_cookies = command('cdp', {'tab':tab,'method':'Storage.getCookies'})['cookies']

            def snapshot():
                update.copy_profile(data, prepared)
                if extension_tool:
                    update.copy(prepared/'Chromium/agent', work/'extension-source-profile')
                (prepared / '.instance.lock').touch(mode=0o600)
                if bindings_tool:
                    native=prepared/'Chromium/agent'
                    saved=json.loads((prepared/'session-agent.json').read_text())
                    row=next(row for row in saved['tabs'] if row['id']==tab)
                    prefs=json.loads((native/'Preferences').read_text())['taiga']['session_storage_tabs']
                    space=prefs[tab] or namespace_for_tab(tab)
                    (work/'source-session.snss').write_bytes(snss([row],[space]))
                    (work/'source-session-profile').mkdir(mode=0o700)
                    update.copy(native/'Session Storage',work/'source-session-profile/Session Storage')

            restart(before_launch=snapshot)
            seed('previous')
            if file_system_tool:
                command('cdp', {'tab':tab,'method':'Storage.setCookies','params':{'cookies':[{
                    'name':'taiga_owned_independent','value':'retained','domain':'owned-cookie-retention.invalid',
                    'path':'/','secure':True,'httpOnly':True,'expires':2000000000}]}})
            if merge_tool:
                assert evaluate("localStorage.setItem('obsolete-transaction-key','previous'); true")
                other = command('open', {'url': base.replace('127.0.0.1', 'localhost')})['id']
                until(lambda: command('evaluate', {'tab': other, 'expression': 'document.title'}) ==
                      'TAIGA storage transaction', 'Independent origin did not load')
                assert command('evaluate', {'tab': other, 'expression':
                    "localStorage.setItem('retained-transaction-key','🌲\\u0000Сохранить'); true"})
                command('close', {'tab': other})
                until(lambda: not any(row['id'] == other for row in command('tabs', {})),
                      'Independent tab did not close')
            with (patch.object(update.mac, 'data_directory', return_value=data),
                  patch.object(update.mac, 'export_defaults', side_effect=defaults_export),
                  patch.object(update.mac, 'import_defaults', side_effect=defaults_import)):
                journals = []

                def prepare_complete(package_path):
                    nonlocal coordinator_counts, session_proof, merge_proof
                    original = update.profile_hash(data, update.VOLATILE)
                    cookie_result = work/('prepared-cookies-'+uuid4().hex)
                    cookie_profile.prepare(app,prepared/'Chromium/agent',data,'agent',incoming_cookies,cookie_result,
                                           expected_source_files=coordinator.cookie_files(prepared/'Chromium/agent'))
                    cookie_data=cookie_result/'data'
                    assert update.profile_hash(data, update.VOLATILE) == original, 'The cookie clone changed the actual destination'
                    receipt = cookie_result/'receipt.json'
                    output = work/('coordinated-'+uuid4().hex)
                    tools = coordinator.Tools(merge_tool,file_system_tool,session_tool,bindings_tool)
                    coordinator_counts = coordinator.prepare(app,prepared/'Chromium/agent',data,cookie_data,receipt,'agent',
                        work/'source-session.snss',identity,tools,[extension_tabs['selected'][0]],output)
                    session_proof = json.loads((output/'session-transfer/manifest.json').read_text())
                    merge_proof = {'sourceRows':coordinator_counts['sourceLocalRows'],'verified':True}
                    coordinator.package(app,output,package_path)

                def prepare_extensions():
                    nonlocal extension_proof
                    if not extension_tool:return
                    native=data/'Chromium/agent';ready=prepared/'Chromium/agent'
                    transfer=work/('extension-transfer-'+uuid4().hex)
                    extension_proof=merge_extension_settings(extension_tool, work/'extension-source-profile', native,
                                                             transfer, [extension_tabs['selected'][0]])
                    for area in EXTENSION_AREAS:
                        if (ready/area).exists():shutil.rmtree(ready/area)
                        update.copy(transfer/area, ready/area)

                def prepare_session():
                    nonlocal session_proof
                    if not bindings_tool:return None
                    native=data/'Chromium/agent';ready=prepared/'Chromium/agent'
                    transfer=work/('session-transfer-'+uuid4().hex)
                    session_proof=merge_session(session_tool,work/'source-session-profile/Session Storage',native/'Session Storage',
                        work/'source-session.snss',identity,bindings_tool,native/'Preferences',transfer)
                    # This layer of the prepared profile is the current native
                    # baseline; the explicit transfer carries its merged result.
                    shutil.rmtree(ready/'Session Storage')
                    update.copy(native/'Session Storage',ready/'Session Storage')
                    shutil.copy2(native/'Preferences',ready/'Preferences')
                    return transfer

                def verify_session(imported):
                    if not bindings_tool:return
                    assert evaluate("sessionStorage.getItem('taiga-transaction')")=='previous'
                    tabs=command('tabs',{})
                    assert any(row['id']==imported_id for row in tabs)==imported
                    if imported:
                        until(lambda:command('evaluate',{'tab':imported_id,'expression':'document.title'})=='TAIGA storage transaction',
                              'Imported session tab did not load')
                        assert command('evaluate',{'tab':imported_id,'expression':"sessionStorage.getItem('taiga-transaction')"})=='incoming'

                def install():
                    nonlocal merge_proof
                    if file_system_tool:
                        prepare_complete(package)
                        journals.append(site.install(app, package, backups))
                        return
                    if merge_tool:
                        source = prepared / 'Chromium/agent/Local Storage/leveldb'
                        baseline = data / 'Chromium/agent/Local Storage/leveldb'
                        destination = work / 'merged-local-storage'
                        merge_proof = merge(merge_tool, source, baseline, destination)
                        source.rename(work / 'unmerged-source-local-storage')
                        destination.rename(source)
                    prepare_extensions()
                    site.prepare(app, prepared, 'agent', package, session_transfer=prepare_session())
                    journals.append(site.install(app, package, backups))

                restart(before_launch=install)
                # Verify the installed selection before the readback deliberately
                # opens/selects other pages. Those later UI actions are expected
                # to change the selected tab, but not the installed generation.
                assert update.verify(journals[0])['phase'] == 'verified'
                verify('incoming')
                verify_session(True)
                if merge_tool:
                    assert evaluate("localStorage.getItem('obsolete-transaction-key')") is None
                    other = command('open', {'url': base.replace('127.0.0.1', 'localhost')})['id']
                    until(lambda: command('evaluate', {'tab': other, 'expression':
                        "localStorage.getItem('retained-transaction-key') === '🌲\\u0000Сохранить'"}),
                        'Independent origin lost its saved text')
                    command('close', {'tab': other})
                    until(lambda: not any(row['id'] == other for row in command('tabs', {})),
                          'Independent verification tab did not close')
                if merge_tool:
                    def check_persisted():
                        nonlocal persisted_merge
                        persisted_merge = verify_data(merge_tool,
                            prepared / 'Chromium/agent/Local Storage/leveldb',
                            data / 'Chromium/agent/Local Storage/leveldb')
                    restart(before_launch=check_persisted)
                    verify_session(True)
                restart(before_launch=lambda: journals.append(site.rollback(journals[0], backups)))
                assert update.verify(journals[1])['phase'] == 'verified'
                verify('previous')
                verify_session(False)

                def interrupted_install():
                    second = work / 'interrupted-package'
                    if file_system_tool:
                        prepare_complete(second)
                    else:
                        prepare_extensions()
                        site.prepare(app, prepared, 'agent', second, session_transfer=prepare_session())
                    rename = Path.rename

                    def interrupt(path, destination):
                        if path.name == 'Chromium' and path.parent.name == 'incoming':
                            raise KeyboardInterrupt
                        return rename(path, destination)

                    try:
                        with patch.object(Path, 'rename', interrupt):
                            site.install(app, second, backups)
                    except KeyboardInterrupt:
                        marker = (data / '.instance.lock').read_text().strip()
                        assert len(marker) == 32
                        journal = backups / marker / 'journal.json'
                        update.recover(journal)
                        journals.append(journal)
                    else:
                        raise AssertionError('Directory-move interruption did not fire')

                restart(before_launch=interrupted_install)
                assert update.verify(journals[2])['phase'] == 'recovered_verified'
                verify('previous')
                verify_session(False)
            proof = {'build': int(command('status', {})['build']), 'nativeCookieAndLocalAndIndexedDB': True,
                    'nativeLegacyFileSystem': True,
                    'nativeWorkerAndLegacyCache': True,
                    'normalInstall': True, 'rollback': True, 'interruptedMoveRecovery': True,
                    'nativeSessionCheckpoint': True, 'keychainUIBlocked': True,
                    'ownedDefaultsSuite': True, 'personalBrowserTouched': False}
            if merge_tool:
                proof['localStorageMerge'] = merge_proof
                proof['localStorageDataAfterNativeRestart'] = persisted_merge
                proof['obsoleteSourceKeysRemovedAndIndependentOriginRetained'] = True
            if bindings_tool:
                proof['jointSessionAndWebsiteStores'] = True
                proof['sameOriginTargetSessionRetained'] = True
                proof['importedSessionDataAcrossRestart'] = True
                proof['sessionMerge'] = session_proof
            if extension_tool:
                proof['jointExtensionLocalAndSyncStores'] = True
                proof['independentExtensionDataRetained'] = True
                proof['extensionStoresAfterRollbackAndRecovery'] = True
                proof['extensionMerge'] = {'sourceStores':extension_proof['sourceStores'], 'sourceRows':extension_proof['sourceRows']} if extension_proof else None
            if file_system_tool:
                proof['coherentPreparationPipeline'] = True
                proof['nativeCookieCloneRetainsActualBaseline'] = True
                proof['destinationOnlyCookieRetained'] = True
                proof['allStoreMergeCounts'] = coordinator_counts
            return proof
    finally:
        # These transaction generations contain only this test's synthetic data.
        for journal in backups.glob('*/journal.json'):
            record = json.loads(journal.read_text())
            identifier = record['id']
            stage = app.parent / ('.taiga-update-' + identifier)
            if stage.exists():
                shutil.rmtree(stage)
            for folder in record.get('retainedProfiles', []):
                path = Path(folder)
                assert profiles and path.parent == profiles[0].parent
                assert path.name.startswith('.taiga-profile-' + identifier + '-')
                if path.exists():
                    shutil.rmtree(path)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--merge-tool', type=Path)
    parser.add_argument('--bindings-tool', type=Path)
    parser.add_argument('--session-tool', type=Path)
    parser.add_argument('--extension-tool', type=Path)
    parser.add_argument('--file-system-tool', type=Path)
    args = parser.parse_args()
    if args.bindings_tool and not (args.merge_tool and args.session_tool):parser.error('--bindings-tool requires --merge-tool and --session-tool')
    if args.file_system_tool and not (args.bindings_tool and args.merge_tool and args.session_tool and args.extension_tool):
        parser.error('--file-system-tool enables the full coordinator and requires all other maintenance tools')
    with TemporaryDirectory(prefix='taiga-storage-transaction-') as directory:
        with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                proof = exercise(args.app.resolve(), f'http://127.0.0.1:{server.server_port}/', Path(directory).resolve(),
                                 args.merge_tool, args.bindings_tool, args.session_tool, args.extension_tool, args.file_system_tool)
            finally:
                server.shutdown()
    print(json.dumps(proof))
