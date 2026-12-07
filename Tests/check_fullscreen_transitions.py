"""Native fullscreen/occlusion regression, using only a local synthetic page."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread

from check_panel_layout import Fixture
from check_webrtc import native_test_profile, wait_for


def check(command, origin):
    before = command('geometry', {})['window']
    selected = next(t['id'] for t in command('tabs', {}) if t['active'])
    tab = command('open', {'url': origin + '/fullscreen'})['id']
    results = []

    def page():
        return command('evaluate', {'tab': tab, 'expression':
            '({width:innerWidth,height:innerHeight,visible:document.visibilityState,stamp:window.layoutStamp||window.ownedUI?.stamp,fullscreen:Boolean(document.fullscreenElement)})'})

    def settled(fullscreen, html):
        g = command('geometry', {'diagnostics': True})
        overlays = any('Transition' in w['class'] and w['visible'] for w in g['nativeWindows'])
        return g if g['fullscreen'] == fullscreen and g['pageFullscreen'] == html and not overlays and g['surfaces'] else None

    def record(label, fullscreen, html):
        g = wait_for(lambda: settled(fullscreen, html))
        state = page()
        assert state['fullscreen'] == html
        if html:
            assert len(g['surfaces']) == 1
            assert state['width'] == g['window']['width'] and state['height'] == g['window']['height']
        results.append({'case': label, 'window': g['window'], 'surfaces': g['surfaces'], 'page': state})

    try:
        wait_for(lambda: page().get('stamp'))
        wait_for(lambda: page()['visible'] == 'visible')
        for cycle in range(3):
            command('window', {'fullscreen': True})
            record(f'browser-enter-{cycle}', True, False)
            command('evaluate', {'tab': tab, 'expression': 'document.documentElement.requestFullscreen(); true'})
            record(f'html-enter-in-browser-{cycle}', True, True)
            command('evaluate', {'tab': tab, 'expression': 'document.exitFullscreen(); true'})
            record(f'html-exit-keeps-browser-{cycle}', True, False)
            command('window', {'fullscreen': False})
            record(f'browser-exit-{cycle}', False, False)
            assert command('geometry', {})['window'] == before
        command('evaluate', {'tab': tab, 'expression': 'document.documentElement.requestFullscreen(); true'})
        record('html-opens-native-fullscreen', True, True)
        command('evaluate', {'tab': tab, 'expression': 'document.exitFullscreen(); true'})
        record('html-exit-restores-normal-window', False, False)
        assert command('geometry', {})['window'] == before
        assert len({row['page']['stamp'] for row in results}) == 1, 'Fullscreen reloaded the document'
        return {'build': command('status', {})['build'], 'cases': results}
    finally:
        command('evaluate', {'tab': tab, 'expression': 'if(document.fullscreenElement)document.exitFullscreen(); true'})
        command('window', {'fullscreen': False})
        wait_for(lambda: settled(False, False))
        command('close', {'tab': tab})
        command('activate', {'tab': selected})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path)
    args = parser.parse_args()
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    try:
        with native_test_profile(args.app) as (command, _restart):
            print(json.dumps(check(command, f'http://127.0.0.1:{server.server_port}'), indent=2))
    finally:
        server.shutdown()
        server.server_close()


if __name__ == '__main__':
    main()
