"""Check that normal page translation works with missing Apple language models."""
import argparse
from hashlib import sha256
from html import escape
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
from threading import Thread

from check_translation_switch import until
from check_webrtc import native_test_profile


FIXTURES = {
    'uk': ('Зустріч відбудеться в понеділок о 12:00.', ('понедельник', '12')),
    'ar': ('المتحف مغلق يوم الاثنين. سعر التذكرة 12 يورو.', ('понедельник', '12')),
    'ja': ('美術館は月曜日に休館です。チケットは12ユーロです。', ('понедельник', '12')),
    'pl': ('Muzeum jest zamknięte w poniedziałki. Bilet kosztuje 12 euro.', ('понедельник', '12')),
    'zh-Hant': ('博物館星期一閉館。門票價格為12歐元。', ('понедельник', '12')),
    'en': ('The museum is closed on Mondays. Admission is free for children.',
           ('понедельник', 'вход', 'бесплат|свобод', 'детей')),
    'he': ('מספר ההזמנה הוא 1042. דמי המשלוח הם 30 שקלים.', ('1042', '30', 'доставк')),
    'be': ('Музей зачынены ў панядзелак. Квіток каштуе 12 еўра.', ('понедельник', r'12\s+евро')),
}


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        language = self.path.removeprefix('/')
        if language not in FIXTURES:
            self.send_error(404)
            return
        original, _ = FIXTURES[language]
        body = (f'<!doctype html><html lang="{language}"><meta charset="utf-8">'
                f'<p>{escape(original)}</p>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(command, base, languages):
    command('settings', {'autoTranslate': False})
    results = {}
    for language in languages:
        original, expected = FIXTURES[language]
        tab = command('open', {'url': f'{base}/{language}'})['id']

        def status(operation='status'):
            return command('translate', {'tab': tab, 'operation': operation})

        def content():
            return command('evaluate', {'tab': tab, 'expression': 'document.querySelector("p")?.textContent'})

        until(lambda: content() == original, f'The {language} fixture did not load')
        status('translate')

        def finished():
            state = status()
            if not state['translating'] and not state['translated']:
                raise AssertionError(f'{language} fell back to {state["message"]}')
            return state['translated'] and not state['translating']

        until(finished, f'{language} translation did not finish', timeout=220)
        rendered = content()
        assert all(re.search(pattern, rendered, re.IGNORECASE) for pattern in expected), (language, rendered)
        assert status()['missingLanguages'] == []
        geometry = command('geometry', {})
        assert geometry['keychainUIBlocked'] and not geometry['sheet'] and not geometry['modalWindow']
        status('original')
        assert content() == original
        results[language] = rendered
        command('close', {'tab': tab})
    return results


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('languages', nargs='+', choices=sorted(FIXTURES))
    parser.add_argument('--report', type=Path)
    parser.add_argument('--require-apple-refusal', action='store_true',
                        help='Require actual installed-model availability followed by a valid provider refusal')
    args = parser.parse_args()
    refusals = {}
    if args.require_apple_refusal:
        helper = args.app / 'Contents/Helpers/TAIGA Translation'
        def apple(request):
            result = subprocess.run([str(helper)], input=json.dumps(request),
                                    capture_output=True, text=True, timeout=50, check=True)
            return json.loads(result.stdout)
        for language in args.languages:
            availability = apple({'availability': {'_0': [language]}})
            assert availability['availability']['_0'][language] == 'installed', availability
            reply = apple({'translate': {'source': language, 'items': [
                {'id': 'owned-refusal', 'text': FIXTURES[language][0]}]}})
            assert 'failed' in reply or 'missingModel' in reply, reply
            refusals[language] = {'reportedInstalled': True, 'providerReply': next(iter(reply))}
    profile = None

    def prepare(directory):
        global profile
        profile = directory

    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, prepare_profile=prepare) as (command, _):
                cache = profile / 'TranslationPacks'
                assert not cache.exists()
                results = check(command, f'http://127.0.0.1:{server.server_port}', args.languages)
                files = list(cache.glob('*.zst'))
                assert len(files) >= 4, 'The browser did not obtain local fallback models'
                assert all(sha256(path.read_bytes()).hexdigest() == path.stem for path in files)
                report = {'build': int(command('status', {})['build']), 'rendered': results,
                          'downloadedAndVerified': len(files), 'modalFree': True, 'originalRestored': True,
                          'appleProviderRefusals': refusals}
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(report, ensure_ascii=False))
