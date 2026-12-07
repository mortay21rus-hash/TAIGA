"""Verify that ordinary tabs retain their safe Back and Forward entries after quitting."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from struct import pack
from threading import Thread

from check_translation_switch import until
from check_webrtc import native_test_profile


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def respond(self):
        self.server.hits.append((self.command, self.path))
        form = '<form method="post" action="/submitted"><input name="test" value="fixture"></form>'
        body = ('<!doctype html><meta charset="utf-8"><title>Navigation fixture</title>' + form).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    do_GET = respond
    do_POST = respond


def check(command, restart, server, profile):
    base = f'http://127.0.0.1:{server.server_port}'
    command('settings', {'autoTranslate': False})
    original = command('tabs', {})

    def history(tab):
        result = command('cdp', {'tab': tab, 'method': 'Page.getNavigationHistory'})
        return result['currentIndex'], [entry['url'].removeprefix(base) for entry in result['entries']]

    def evaluate(tab, expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def rows():
        return {tab['id']: tab for tab in command('tabs', {})}

    def loaded(tab, path):
        until(lambda: not rows()[tab]['loading'] and evaluate(tab, '[location.href,document.readyState]')
              == [base + path, 'complete'], f'Navigation to {path} did not finish')

    def navigate(tab, path):
        command('navigate', {'tab': tab, 'url': base + path})
        loaded(tab, path)

    inactive = command('open', {'url': base + '/background-first'})['id']
    loaded(inactive, '/background-first')
    navigate(inactive, '/background-last')

    active = command('open', {'url': base + '/first'})['id']
    loaded(active, '/first')
    navigate(active, '/auth?code=synthetic')
    navigate(active, '/form')
    evaluate(active, 'document.forms[0].submit()')
    loaded(active, '/submitted')
    navigate(active, '/middle')
    navigate(active, '/last')
    evaluate(active, 'history.back()')
    loaded(active, '/middle')
    assert history(active) == (4, ['/first', '/auth?code=synthetic', '/form', '/submitted', '/middle', '/last'])
    assert ('POST', '/submitted') in server.hits
    assert history(inactive) == (1, ['/background-first', '/background-last'])

    server.hits.clear()
    restart()
    assert rows()[active]['active'] and not rows()[inactive]['live']
    loaded(active, '/middle')
    expected = (2, ['/first', '/form', '/middle', '/last'])
    assert history(active) == expected, f'Ordinary navigation history was lost: {history(active)}'
    assert [path for _, path in server.hits if path != '/favicon.ico'] == ['/middle']
    checkpoint = json.loads((profile / 'session-agent.json').read_text())
    saved = next(tab for tab in checkpoint['tabs'] if tab['id'] == active)
    assert saved['navigationTrail']['selected'] == expected[0]
    assert [entry['url'].removeprefix(base) for entry in saved['navigationTrail']['entries']] == expected[1]

    evaluate(active, 'history.forward()')
    loaded(active, '/last')
    evaluate(active, 'history.back()')
    loaded(active, '/middle')
    assert history(active) == expected
    command('activate', {'tab': inactive})
    loaded(inactive, '/background-last')
    assert history(inactive) == (1, ['/background-first', '/background-last'])
    assert all(method == 'GET' and path not in ('/auth?code=synthetic', '/submitted')
               for method, path in server.hits)
    for tab in (inactive, active):
        command('close', {'tab': tab})
    until(lambda: command('tabs', {}) == original, 'Test tabs did not close cleanly')
    return {'build': int(command('status', {})['build']), 'activeEntries': len(expected[1]),
            'restoredAtMiddle': True, 'backAndForward': True, 'backgroundTabLazy': True,
            'backgroundEntries': 2, 'authorizationAndPostExcluded': True, 'originalSessionExact': True}


def check_closed_import(command, restart, server, profile):
    base = f'http://127.0.0.1:{server.server_port}'
    command('settings', {'autoTranslate': False})
    source = profile / 'closed-import-fixture'
    source.mkdir()
    paths = ['/closed-before', '/closed-current', '/closed-after']

    def record(tag, payload=b''):
        return pack('<HB', len(payload) + 1, tag) + payload

    def write_snapshot(generation, tab_id):
        data = b'SNSS' + pack('<i', 102) + record(4, pack('<iiq', tab_id, 1, 13_400_000_000_000_000))
        for index, path in enumerate(paths, start=4):
            url = (base + path).encode()
            body = pack('<iii', tab_id, index, len(url)) + url + b'\0' * (-len(url) % 4)
            body += pack('<iiii', 0, 0, 0, 0)  # Empty title/state, transition and GET mask.
            data += record(1, pack('<i', len(body)) + body)
        (source / f'Tabs_{generation}').write_bytes(data + record(255))

    def closed_rows():
        return command('history', {'operation': 'closed'})['items']

    def preview():
        return command('migration', {'operation': 'preview_closed_tabs', 'path': str(source)})

    old = [{'id': f'local-{i}', 'url': base + f'/old/{i}', 'title': 'Local history', 'pinned': False}
           for i in range(30)]
    restart(before_launch=lambda: (profile / 'closed-tabs-agent.json').write_text(json.dumps(old)))
    before = command('tabs', {})
    assert closed_rows() == old[::-1]
    write_snapshot(100, 51)
    pending = preview()
    assert pending['kind'] == 'closed' and pending['added'] == 1 and pending['remainingSpace'] == 70
    assert pending['items'][0]['historyEntries'] == 2 and closed_rows() == old[::-1]
    item = pending['items'][0]
    server.hits.clear()
    result = command('migration', {'operation': 'import_closed_tabs', 'previewID': pending['previewID'],
                                   'tabIDs': [item['id']]})
    assert result['added'] == 1 and command('tabs', {}) == before and not server.hits
    restart()
    assert closed_rows()[:-1] == old[::-1] and closed_rows()[-1]['id'] == item['id']
    restored = command('history', {'operation': 'reopen', 'profile': 'agent', 'id': item['id']})['id']

    def at(path):
        return command('evaluate', {'tab': restored, 'expression': 'location.href'}) == base + path

    until(lambda: at(paths[1]), 'The imported closed page did not reopen')
    history = command('cdp', {'tab': restored, 'method': 'Page.getNavigationHistory'})
    assert history['currentIndex'] == 1
    assert [row['url'] for row in history['entries']] == [base + path for path in paths]
    command('evaluate', {'tab': restored, 'expression': 'history.back()'})
    until(lambda: at(paths[0]), 'The imported Back entry did not reopen')
    command('evaluate', {'tab': restored, 'expression': 'history.go(2)'})
    until(lambda: at(paths[2]), 'The imported Forward entry did not reopen')
    assert closed_rows() == old[::-1]
    write_snapshot(200, 99)
    repeated = preview()
    assert repeated['added'] == 0 and repeated['alreadyPresent'] == 1
    assert command('migration', {'operation': 'cancel_import'})['cancelled']
    return {'legacyEntriesPreserved': len(old), 'noPagesOpenedDuringImport': True,
            'durableHistory': True, 'backAndForward': True, 'renumberedSourceDoesNotResurrect': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    profile = None

    def prepare(directory):
        global profile
        profile = directory

    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        server.hits = []
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, prepare_profile=prepare) as (command, restart):
                proof = check(command, restart, server, profile)
                proof['closedImport'] = check_closed_import(command, restart, server, profile)
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof))
