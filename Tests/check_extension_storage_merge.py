"""Read transferred local/sync settings through real extension APIs in disposable profiles."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

SOURCE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SOURCE / 'Scripts'))
from check_translation_switch import until
from check_webrtc import native_test_profile
from merge_extension_storage import AREAS, merge
import taiga_update as update


def package(directory):
    # Only the derived public key leaves these short-lived subprocess pipes.
    private = subprocess.run(['openssl', 'genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048'],
                             capture_output=True, check=True).stdout
    public = subprocess.run(['openssl', 'pkey', '-pubout', '-outform', 'DER'], input=private,
                            capture_output=True, check=True).stdout
    del private
    identifier = ''.join(chr(97 + int(n, 16)) for n in hashlib.sha256(public).hexdigest()[:32])
    directory.mkdir(mode=0o700)
    (directory / 'manifest.json').write_text(json.dumps({
        'manifest_version':3, 'name':'TAIGA owned storage fixture', 'version':'1.0',
        'key':base64.b64encode(public).decode(), 'permissions':['storage'],
    }))
    (directory / 'view.html').write_text('<!doctype html><title>TAIGA owned extension storage</title>')
    return identifier


def exercise(app, tool, work):
    owned = package(work / 'incoming-extension')
    independent = package(work / 'independent-extension')
    source = work / 'cold-source'
    prepared = work / 'prepared'
    profiles = []
    with native_test_profile(app, prepare_profile=profiles.append) as (command, restart):
        data, = profiles
        native = data / 'Chromium/agent'
        control = command('open', {'url':'about:blank'})['id']
        for identifier, folder in ((owned, 'incoming-extension'), (independent, 'independent-extension')):
            reply = command('cdp', {'tab':control, 'method':'Extensions.loadUnpacked',
                                    'params':{'path':str(work / folder)}})
            assert reply['id'] == identifier, 'The fixture identity differs from its installed public key'
        tabs = {identifier:command('open', {'url':f'chrome-extension://{identifier}/view.html'})['id']
                for identifier in (owned, independent)}

        def evaluate(identifier, script):
            return command('evaluate', {'tab':tabs[identifier], 'expression':script})

        def ready():
            for identifier in tabs:
                until(lambda:evaluate(identifier, 'document.title') == 'TAIGA owned extension storage',
                      'The owned extension document did not load')

        def seed(identifier, value):
            ready()
            literal = json.dumps(value)
            assert evaluate(identifier, '''(async () => {
              await chrome.storage.local.clear(); await chrome.storage.sync.clear();
              await chrome.storage.local.set({choice:VALUE,structure:{text:'🌲',items:[1,true,null]}});
              await chrome.storage.sync.set({choice:VALUE,list:['sync','🌲']});
              return true;
            })()'''.replace('VALUE', literal))

        seed(owned, 'incoming')
        seed(independent, 'source-independent')

        def snapshot_source():
            update.copy(native, source)

        restart(before_launch=snapshot_source)
        ready()
        seed(owned, 'previous')
        seed(independent, 'target-independent')
        assert evaluate(owned, "chrome.storage.local.set({obsolete:true}).then(()=>true)")
        assert evaluate(owned, "chrome.storage.sync.set({obsolete:true}).then(()=>true)")
        source_hash = update.profile_hash(source)
        proof = None

        def install_prepared():
            nonlocal proof
            proof = merge(tool, source, native, prepared, [owned])
            for area in AREAS:
                if (native / area).exists():
                    (native / area).rename(work / ('previous-' + area))
                update.copy(prepared / area, native / area)

        restart(before_launch=install_prepared)

        def verify():
            ready()
            for identifier, expected in ((owned, 'incoming'), (independent, 'target-independent')):
                result = evaluate(identifier, '''(async () => ({
                    local:await chrome.storage.local.get(null),sync:await chrome.storage.sync.get(null)
                }))()''')
                assert result == {
                    'local':{'choice':expected,'structure':{'text':'🌲','items':[1,True,None]}},
                    'sync':{'choice':expected,'list':['sync','🌲']},
                }, 'The native extension storage APIs did not retain the expected generation'
            assert command('geometry', {})['keychainUIBlocked']

        verify()
        restart()
        verify()
        assert update.profile_hash(source) == source_hash, 'The cold source changed'
        report = {
            'developmentBuild':int(command('status', {})['build']),
            'nativeLocalAndSyncReadback':True,'independentDestinationRetained':True,
            'obsoleteMatchingAreaKeysRemoved':True,'secondColdRestartReadback':True,
            'sourceUnchanged':True,'keychainUIBlocked':True,'personalProfilesTouched':False,
            'sourceStores':proof['sourceStores'],'sourceRows':proof['sourceRows'],
            'fullStorageTransactionExercised':False,
        }
    report['cleanNativeShutdownChecked'] = True
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-extension-storage-check-') as temporary:
        report = exercise(args.app, args.tool, Path(temporary).resolve())
    if args.report:
        update.write_json(args.report, report)
    print(json.dumps(report))


if __name__ == '__main__':
    main()
