"""Verify the normal TAIGA translate command with real Hebrew→English→Russian models."""
import argparse
from hashlib import sha256
from html import escape
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
from threading import Thread

from check_translation_switch import until
from check_webrtc import native_test_profile

HEBREW = [
    'החנות סגורה ביום ראשון. משלוח של הזמנה מעל 200 שקלים הוא בחינם.',
    'לא ניתן לבטל את ההזמנה לאחר המשלוח.',
    'יש להחזיר את החבילה בתוך 14 ימים.',
    'הכניסה למוזיאון חינם לילדים מתחת לגיל 12.',
    'נא לא לשלוח את פרטי כרטיס האשראי בדואר אלקטרוני.',
    'מספר ההזמנה הוא 1042. דמי המשלוח הם 30 שקלים.',
]
ORIGINAL = HEBREW + [f'מספר ההזמנה הוא {6000+i}.' for i in range(90)]


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        texts = ORIGINAL
        if self.path == '/cancel':
            texts = [f'{HEBREW[0]} מספר ההזמנה הוא {8000+i}.' for i in range(480)]
        markup = ''.join(f'<p>{escape(value)}</p>' for value in texts)
        body = ('<!doctype html><html lang="he"><meta charset="utf-8"><main>' + markup).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(command, base):
    command('settings', {'autoTranslate': False})
    tab = command('open', {'url': base})['id']

    def translate(tab_id=tab, operation='status'):
        return command('translate', {'tab': tab_id, 'operation': operation})

    def content(tab_id=tab):
        return command('evaluate', {'tab': tab_id, 'expression': 'Array.from(document.querySelectorAll("p"),p=>p.textContent)'})

    until(lambda: content() == ORIGINAL, 'Hebrew fixture did not load')
    initial = translate(operation='translate')
    if 'пока не поддерживает перевод he' in initial['message']:
        raise AssertionError('The normal translate command did not offer a Hebrew fallback')
    def translated():
        state = translate()
        if not state['translating'] and not state['translated']:
            raise AssertionError(f"Offline Hebrew translation stopped: {state['message']}")
        return state['translated'] and not state['translating']

    until(translated, 'Offline Hebrew translation did not finish', timeout=200)
    rendered = content()
    assert len(rendered) == len(ORIGINAL)
    assert '200 шекел' in rendered[0].lower() and 'в воскресенье' in rendered[0].lower()
    assert 'не может быть отмен' in rendered[1].lower()
    assert 'в течение 14 дней' in rendered[2].lower()
    assert 'до 12 лет' in rendered[3].lower()
    assert 'не отправ' in rendered[4].lower() and 'кредитн' in rendered[4].lower()
    assert '1042' in rendered[5] and '30 шекел' in rendered[5].lower()
    assert all(str(6000+i) in value.replace(' ', '') and value != ORIGINAL[i+6]
               for i, value in enumerate(rendered[6:]))
    assert command('evaluate', {'tab': tab, 'expression': '''
      const p=document.createElement('p');
      p.textContent='מספר ההזמנה הוא 6006.';
      document.querySelector('main').append(p); true
    '''}) is True
    until(lambda: 'Номер заказа' in content()[-1] and '6006' in content()[-1],
          'Dynamic Hebrew paragraph did not translate')
    translate(operation='original')
    assert content() == ORIGINAL + ['מספר ההזמנה הוא 6006.']

    cancel = command('open', {'url': base.rstrip('/') + '/cancel'})['id']
    until(lambda: len(content(cancel)) == 480, 'Cancellation fixture did not load')
    before = content(cancel)
    assert translate(cancel, 'translate')['translating']
    translate(cancel, 'original')
    assert content(cancel) == before and not translate(cancel)['translating']
    assert command('activate', {'tab': tab})['id'] == tab
    translate(operation='translate')
    until(lambda: translate()['translated'] and not translate()['translating'],
          'Translation did not work after cancellation')
    assert content()[-1] != 'מספר ההזמנה הוא 6006.' and '6006' in content()[-1]
    geometry = command('geometry', {})
    assert geometry['keychainUIBlocked'] and not geometry['modalWindow'] and not geometry['sheet']
    return {'build': int(command('status', {})['build']), 'numberedNodes': 90,
            'normalTranslationEntryPoint': True, 'dynamicParagraph': True, 'exactOriginal': True,
            'cancellation': True, 'nextTranslation': True, 'modalFree': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--seed-dir', type=Path, help='Use a copy of already verified package bytes')
    parser.add_argument('--verify-cache', action='store_true', help='Inspect the real cache before the disposable browser closes')
    args = parser.parse_args()
    profile = None
    catalog_path = args.app / 'Contents/Resources/OfflineTranslation/catalog.json'
    assets = {}
    if args.seed_dir or args.verify_cache:
        catalog = json.loads(catalog_path.read_text())
        assets = {'engine': catalog['engine'], **catalog['packs']['he']}

    def prepare(directory):
        global profile
        profile = directory
        if args.seed_dir:
            cache = directory / 'TranslationPacks'
            cache.mkdir()
            for asset in assets.values():
                filename = asset['sha256'] + '.zst'
                shutil.copyfile(args.seed_dir / filename, cache / filename)

    def verify_cache():
        for asset in assets.values():
            path = profile / 'TranslationPacks' / (asset['sha256'] + '.zst')
            assert path.stat().st_size == asset['bytes']
            assert sha256(path.read_bytes()).hexdigest() == asset['sha256']

    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, prepare_profile=prepare) as (cmd, restart):
                base = f'http://127.0.0.1:{server.server_port}/'
                result = check(cmd, base)
                if args.verify_cache:
                    verify_cache()
                    result['verifiedCacheAssets'] = len(assets)
                    result['downloadedIntoEmptyCache'] = args.seed_dir is None
                    restart()
                    verify_cache()
                    cmd('window', {'focus': True})
                    cmd('settings', {'autoTranslate': True})
                    tab = cmd('open', {'url': base})['id']
                    def first_line():
                        return cmd('evaluate', {'tab': tab, 'expression': 'document.querySelector("p")?.textContent'})
                    until(lambda: '200 шекел' in (first_line() or '').lower(),
                          'Verified package did not translate automatically after browser restart')
                    result['verifiedCacheAfterRestart'] = True
                    result['automaticAfterRestart'] = True
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(result, ensure_ascii=False))
