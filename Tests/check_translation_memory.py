"""Verify page translation choices across real native memory sleep and wake."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
import time

from check_webrtc import native_test_profile

TEXT = 'The museum is closed on Monday. A ticket costs 12 euros. Children under 12 years enter for free.'


def until(read, accept=bool, seconds=35):
    deadline = time.monotonic() + seconds
    last = None
    while time.monotonic() < deadline:
        last = read()
        if accept(last):
            return last
        time.sleep(.15)
    raise AssertionError('Translation memory fixture did not settle: ' + str(last)[:500])


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == '/page' and self.server.redirect_after_sleep:
            self.send_response(302)
            self.send_header('Location', '/next')
            self.end_headers()
            return
        body = ('<!doctype html><html lang="en"><meta charset="utf-8">'
                '<title>TAIGA translation memory fixture</title>'
                '<main style="height:6000px"><p id="text">' + TEXT + '</p></main>'
                '<script>window.fixtureToken=crypto.randomUUID();'
                'window.initialSession=sessionStorage.getItem("translation-memory");</script>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def exercise(c, server):
    c('settings', {'autoTranslate': True, 'sleepMinutes': 0})
    c('window', {'focus': True})
    baseline = c('tabs', {})
    original = next(t['id'] for t in baseline if t['active'])
    tab = c('open', {'url': f'http://127.0.0.1:{server.server_port}/page'})['id']
    report = {'build': c('status', {})['build'], 'cases': [], 'complete': False,
              'onlyLocalFixture': True, 'physicalDevicesRequested': False}

    def row():
        return next(t for t in c('tabs', {}) if t['id'] == tab)

    def cdp(method, params=None):
        return c('cdp', {'tab': tab, 'method': method, 'params': params or {}})

    def js(expression):
        value = cdp('Runtime.evaluate', {'expression': expression, 'returnByValue': True})
        assert 'exceptionDetails' not in value, 'Owned fixture expression failed'
        return value['result'].get('value')

    def text():
        return js('document.querySelector("#text")?.textContent')

    def translation(operation='status'):
        return c('translate', {'tab': tab, 'operation': operation})

    def ready():
        return not row()['loading'] and js('document.readyState==="complete"&&typeof fixtureToken==="string"')

    def translated():
        state = translation()
        return state['translated'] and not state['translating'] and text() != TEXT

    def original_stays():
        for _ in range(24):
            state = translation()
            assert text() == TEXT and not state['translated'] and not state['translating'], state
            time.sleep(.15)

    def modal_free():
        g = c('geometry', {'diagnostics': True})
        assert g['keychainUIBlocked'] and not g['modalWindowOpen'] and not g['attachedSheetOpen'] and not g['modelSheetOpen']

    def sleep_tab():
        token = js('fixtureToken')
        c('activate', {'tab': original})
        def trim():
            results = c('memory', {'operation': 'trim', 'tab': tab})['results']
            return results[0]['action'] if results else None
        action = until(trim, lambda v: v in ['discarded', 'suspension_requested'])
        until(row, lambda t: t['discarded'] if action == 'discarded' else not t['live'])
        return token, action

    def awake(token, background=False, expect_scroll=True):
        if not background:
            c('activate', {'tab': tab})
        # CDP wakes the owned page normally without changing the selection.
        until(ready)
        assert js('fixtureToken') != token, 'The old document was not released'
        assert js('initialSession') == 'session-value'
        if background:
            assert next(t['id'] for t in c('tabs', {}) if t['active']) == original
        elif expect_scroll:
            until(lambda: js('scrollY'), lambda y: y == 1330)

    try:
        until(ready)
        until(translated, seconds=60)
        russian = text()
        assert 'понедельник' in russian.lower() and '12' in russian
        geometry = c('geometry', {})
        assert geometry['appActive'] and js('document.visibilityState') == 'visible'
        js('sessionStorage.setItem("translation-memory","session-value");scrollTo(0,1330);true')
        for mode in ['automatic', 'original', 'manual']:
            if mode == 'original':
                translation('original')
                assert text() == TEXT
            elif mode == 'manual':
                c('settings', {'autoTranslate': False})
                translation('translate')
                until(translated, seconds=60)
            token, action = sleep_tab()
            awake(token)
            if mode == 'original':
                original_stays()
            else:
                until(translated, seconds=60)
                assert text() == russian
            modal_free()
            report['cases'].append({'mode': mode, 'action': action, 'newDocument': True,
                                    'sessionStorageExact': True, 'scrollY': 1330})

        c('settings', {'autoTranslate': True})
        translation('original')
        token, action = sleep_tab()
        awake(token, background=True)
        original_stays()
        c('activate', {'tab': tab})
        until(lambda: js('scrollY'), lambda y: y == 1330)
        report['backgroundMCPWakeKeptOriginalAndSelection'] = True

        old = js('fixtureToken')
        cdp('Page.reload')
        until(ready)
        until(lambda: js('fixtureToken'), lambda value: value != old)
        until(translated, seconds=60)
        report['ordinarySameURLReloadResetsChoice'] = True

        translation('original')
        js('scrollTo(0,1330);true')
        token, action = sleep_tab()
        server.redirect_after_sleep = True
        awake(token, expect_scroll=False)
        until(lambda: js('location.pathname'), lambda p: p == '/next')
        until(translated, seconds=60)
        report['redirectDoesNotInheritOldChoice'] = True
        modal_free()
        report['complete'] = True
    finally:
        c('close', {'tab': tab})
        until(lambda: c('tabs', {}), lambda rows: all(t['id'] != tab for t in rows))
        c('activate', {'tab': original})
        report['originalSessionExact'] = c('tabs', {}) == baseline
    assert report['complete'] and report['originalSessionExact']
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        server.redirect_after_sleep = False
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with native_test_profile(args.app, foreground=True) as (c, _restart):
                result = exercise(c, server)
        finally:
            server.shutdown()
            thread.join(timeout=2)
    if args.report:
        args.report.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
        args.report.chmod(0o600)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == '__main__':
    main()
