"""Check scroll restoration when a woken page grows after the load event."""
import argparse
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
from time import sleep

from check_translation_switch import until
from check_webrtc import native_command


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path not in ('/restore', '/manual'):
            self.send_error(404)
            return
        self.server.visits[self.path] += 1
        delayed = self.server.visits[self.path] > 1
        height = 1250 if delayed else 5000
        content = ('setTimeout(() => { document.querySelector("main").style.height = "5000px";'
                   ' document.documentElement.dataset.tall = "yes"; }, 2400);' if delayed
                   else 'document.documentElement.dataset.tall = "yes";')
        body = (f'<!doctype html><meta charset="utf-8"><title>TAIGA scroll fixture</title>'
                f'<main id="content" style="height:{height}px">Article</main><script>{content}</script>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def check(command, base):
    command('settings', {'autoTranslate': False})
    initial = command('tabs', {})
    control = next(row['id'] for row in initial if row['active'])
    scroll = {}
    for path, manual in (('/restore', False), ('/manual', True)):
        tab = command('open', {'url': base + path})['id']

        def row():
            return next(row for row in command('tabs', {}) if row['id'] == tab)

        def evaluate(expression):
            return command('evaluate', {'tab': tab, 'expression': expression})

        try:
            until(lambda: evaluate('document.documentElement.dataset.tall === "yes"'), 'Initial article did not load')
            assert evaluate('scrollTo(0, 1650); scrollY') == 1650
            command('activate', {'tab': control})
            result = command('memory', {'operation': 'trim', 'tab': tab})['results']
            assert result == [{'id': tab, 'action': 'suspension_requested'}], result
            until(lambda: not row()['live'], 'Background article renderer was not released')
            assert row()['url'] == base + path

            command('activate', {'tab': tab})
            until(lambda: not row()['loading'] and evaluate('document.readyState === "complete" && !!document.querySelector("main")'),
                  'Woken article did not load')
            assert not evaluate('document.documentElement.dataset.tall === "yes"')
            assert evaluate('scrollY') == 0, 'Restoration scrolled before the target was available'
            if manual:
                assert evaluate('scrollTo(0, 120); scrollY') == 120
            until(lambda: evaluate('document.documentElement.dataset.tall === "yes"'), 'The delayed content did not arrive')
            expected = 120 if manual else 1650
            until(lambda: abs(evaluate('scrollY') - expected) < 2,
                  f'Late content failed to preserve position {expected}.', timeout=8)
            if manual:
                sleep(1.7)
                assert evaluate('scrollY') == expected
            scroll[path] = evaluate('scrollY')
        finally:
            command('close', {'tab': tab})
            until(lambda: command('tabs', {}) == initial, 'Original tab session was not restored')
    return {'build': int(command('status', {})['build']), 'releasedBothRenderers': True,
            'restoredAfterDelayedContent': scroll['/restore'], 'manualPositionPreserved': scroll['/manual'],
            'exactSession': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        server.visits = Counter()
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_command(args.app) as command:
                proof = check(command, f'http://127.0.0.1:{server.server_port}')
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof))
