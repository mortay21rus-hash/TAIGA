"""Verify euro prices in real offline page translation."""
import argparse
from html import escape
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
from threading import Thread

from check_translation_switch import until
from check_webrtc import native_test_profile

TEXT = {
    'sq': 'Muzeu është i mbyllur të hënën. Një biletë kushton 12 euro.',
    'ko': '박물관은 월요일에 문을 닫습니다. 입장권은 12유로입니다.',
}


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        language = self.path.strip('/')
        if language not in TEXT:
            self.send_error(404)
            return
        markup = (f'<!doctype html><html lang="{language}"><meta charset="utf-8">'
                  f'<p lang="{language}">{escape(TEXT[language])}</p></html>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(markup)))
        self.end_headers()
        self.wfile.write(markup)


def check(command, base):
    command('window', {'focus': True})
    command('settings', {'autoTranslate': True})
    baseline = command('tabs', {})
    results = {}
    for language, original in TEXT.items():
        tab = command('open', {'url': f'{base}/{language}'})['id']

        def content():
            return command('evaluate', {'tab': tab, 'expression': 'document.querySelector("p")?.textContent'})

        def translation(operation='status'):
            return command('translate', {'tab': tab, 'operation': operation})

        try:
            until(content, f'{language} fixture did not load')

            def finished():
                state = translation()
                if state['translating'] or not state['message']:
                    return False
                assert state['translated'], state['message']
                return True

            until(finished, f'{language} translation did not finish', timeout=200)
            rendered = content()
            assert 'понедельник' in rendered.lower(), rendered
            assert re.search(r'(?:€\s*12\b|\b12\s*(?:€|евро\b))', rendered, re.IGNORECASE), rendered
            assert not re.search(r'\$|доллар|12[а-яё]+\s+евро', rendered, re.IGNORECASE), rendered
            geometry = command('geometry', {})
            assert not geometry['modalWindow'] and not geometry['sheet']
            translation('original')
            assert content() == original
            results[language] = rendered
        finally:
            command('close', {'tab': tab})
            until(lambda: command('tabs', {}) == baseline, 'Original session did not restore')
    return {'build': int(command('status', {})['build']), 'translatedPrices': results,
            'automatic': True, 'originalsRestored': True, 'modalFree': True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app) as (command, _):
                report = check(command, f'http://127.0.0.1:{server.server_port}')
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(report, ensure_ascii=False))


if __name__ == '__main__':
    main()
