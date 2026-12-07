"""Native regression: a mini-app plus vertical tabs must not crush the main page."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread

from check_webrtc import native_test_profile, wait_for


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = b'''<!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
        <title>TAIGA panel layout</title><style>body{margin:0}main{width:100%}
        @media(max-width:600px){main{display:grid;grid-template-columns:1fr}}</style>
        <main>Responsive panel</main><script>window.layoutStamp=crypto.randomUUID()</script>'''
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(command, origin):
    before = command('geometry', {})['window']
    settings = command('settings', {})
    selected = next(t['id'] for t in command('tabs', {}) if t['active'])
    library = command('miniapps', {})
    assert not library['active'] and not library['assistant']['open'], 'Use an isolated profile without an open auxiliary page'
    tab = None
    app = None
    results = []

    def viewport(target):
        return command('evaluate', {'tab': target, 'expression':
            '({width:innerWidth,height:innerHeight,visible:document.visibilityState,stamp:window.layoutStamp||window.ownedUI?.stamp})'})

    def sample(label):
        wait_for(lambda: viewport(tab)['visible'] == 'visible')
        main = viewport(tab)
        mini = viewport(app['tab'])
        assert main['width'] >= 320, f"{label}: main page was crushed to {main['width']} CSS pixels"
        assert mini['width'] >= 320, f"{label}: mini-app was crushed to {mini['width']} CSS pixels"
        result = {'case': label, 'window': command('geometry', {})['window'], 'main': main, 'mini': mini}
        results.append(result)
        return result

    try:
        command('settings', {'autoTranslate': False, 'sidebar': False, 'showBookmarks': False})
        command('miniapps', {'operation': 'settings', 'showRail': True})
        tab = command('open', {'url': origin + '/main'})['id']
        wait_for(lambda: viewport(tab).get('stamp'))
        old_ids = {a['id'] for a in library['apps']}
        added = command('miniapps', {'operation': 'add', 'title': 'TAIGA panel layout', 'url': origin + '/mini'})
        app = next(a for a in added['apps'] if a['id'] not in old_ids)
        command('window', {'width': 760, 'height': 540, 'focus': True})
        command('settings', {'sidebar': True})
        command('miniapps', {'operation': 'open', 'id': app['id']})
        wait_for(lambda: viewport(app['tab']).get('stamp'))
        sample('open-miniapp-with-vertical-tabs')
        command('window', {'width': 760, 'height': 540})
        sample('resize-below-combined-minimum')
        command('settings', {'sidebar': False})
        command('window', {'width': 760, 'height': 540})
        sample('horizontal-tabs-allow-original-minimum')
        assert command('geometry', {})['window']['width'] == 760, 'Closing the tab sidebar must release the wider window minimum'
        command('settings', {'sidebar': True})
        sample('open-vertical-tabs-with-miniapp')
        return {'build': command('status', {})['build'], 'cases': results}
    finally:
        if app:
            command('miniapps', {'operation': 'remove', 'id': app['id']})
            wait_for(lambda: all(a['id'] != app['id'] for a in command('miniapps', {})['apps']))
        command('miniapps', {'operation': 'settings', 'showRail': library['showRail']})
        command('settings', {k: settings[k] for k in ('autoTranslate', 'sidebar', 'showBookmarks')})
        if tab:
            command('close', {'tab': tab})
        command('activate', {'tab': selected})
        command('window', before)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path)
    args = parser.parse_args()
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    try:
        with native_test_profile(args.app) as (command, _restart):
            result = check(command, f'http://127.0.0.1:{server.server_port}')
            print(json.dumps(result, indent=2))
    finally:
        server.shutdown()
        server.server_close()


if __name__ == '__main__':
    main()
