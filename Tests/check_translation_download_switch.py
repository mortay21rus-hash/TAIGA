"""Check that an in-progress language download survives switching tabs."""
import argparse
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import re
from threading import Thread

from check_offline_missing_models import FIXTURES, Fixture
from check_translation_switch import until
from check_webrtc import native_test_profile


def check(command, base, cache, assets, language):
    command('settings', {'autoTranslate': False})
    initial = command('tabs', {})
    original_selection = next(tab['id'] for tab in initial if tab['active'])
    tab = command('open', {'url': f'{base}/{language}'})['id']
    original, expected = FIXTURES[language]
    paths = {kind: cache / (asset['sha256'] + '.zst') for kind, asset in assets.items()}
    total = sum(asset['bytes'] for asset in assets.values())
    observed = None

    def status(operation='status'):
        return command('translate', {'tab': tab, 'operation': operation})

    def content():
        return command('evaluate', {'tab': tab, 'expression': 'document.querySelector("p")?.textContent'})

    def partial_download():
        nonlocal observed
        state = status()
        observed = state.get('download')
        return state['translating'] and observed and 0 < observed['percent'] < 100

    try:
        until(lambda: content() == original, f'The {language} fixture did not load')
        assert not cache.exists(), 'The fixture must start with a cold model cache'
        assert status('translate')['translating']
        until(partial_download, 'Did not observe actual bytes while the language pack was downloading', timeout=50)
        assert observed['source'] == language and observed['target'] == 'en'
        assert observed['totalBytes'] == total and observed['percent'] == observed['receivedBytes'] * 100 // total
        command('activate', {'tab': original_selection})
        assert 'download' not in status() and not status()['translating'] and content() == original
        print('Switched tabs while the language model was still downloading', flush=True)
        until(lambda: all(path.is_file() for path in paths.values()),
              'The language package did not finish while the original tab was inactive', timeout=240)
        for kind, path in paths.items():
            assert path.stat().st_size == assets[kind]['bytes']
            assert sha256(path.read_bytes()).hexdigest() == assets[kind]['sha256']
        assert 'download' not in status() and not status()['translating'] and content() == original
        command('activate', {'tab': tab})
        until(lambda: status()['translated'] and not status()['translating'],
              'The original tab did not resume translation using the downloaded package')
        rendered = content()
        assert all(re.search(pattern, rendered, re.IGNORECASE) for pattern in expected), rendered
        assert 'download' not in status()
        status('original')
        assert content() == original
        geometry = command('geometry', {})
        assert geometry['keychainUIBlocked'] and not geometry['sheet'] and not geometry['modalWindow']
    finally:
        command('close', {'tab': tab})
        until(lambda: command('tabs', {}) == initial, 'Original tab session was not restored')
    return {'build': int(command('status', {})['build']), 'verifiedFiles': len(paths), 'partialDownload': observed,
            'finishedInBackground': True, 'inactiveTextUnchanged': True, 'resumedOnSelection': True,
            'exactOriginal': True, 'modalFree': True, 'exactSession': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--language', choices=sorted(set(FIXTURES) - {'en'}), default='ja')
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    catalog = json.loads((args.app / 'Contents/Resources/OfflineTranslation/catalog.json').read_text())
    assets = {'engine': catalog['engine'], **catalog['packs'][args.language]}
    profile = None

    def prepare(directory):
        global profile
        profile = directory

    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, prepare_profile=prepare, foreground=True) as (command, _):
                proof = check(command, f'http://127.0.0.1:{server.server_port}',
                              profile / 'TranslationPacks', assets, args.language)
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof), flush=True)
