"""Exercise native fullscreen transitions with local pages and real AppKit occlusion."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from threading import Thread

from check_panel_layout import Fixture
from check_webrtc import native_test_profile, wait_for


def cover_fullscreen(command, frame):
    helper = Path(__file__).with_name('fixtures') / 'FullscreenCover.swift'
    center = [str(frame[p] + frame[size] / 2) for p, size in [('x', 'width'), ('y', 'height')]]
    with subprocess.Popen(['xcrun', 'swift', str(helper), *center], stdin=subprocess.PIPE) as cover:
        def occluded():
            assert cover.poll() is None, 'Test cover closed before TAIGA hid the embedded page'
            g = command('geometry', {'diagnostics': True})
            main = next(w for w in g['nativeWindows'] if w['main'])
            return main['occluded'] and g['fullscreen'] and g['pageFullscreen'] and not g['surfaces']

        wait_for(occluded)
        cover.stdin.close()
        assert cover.wait(timeout=6) == 0


def check(command, origin):
    before = command('geometry', {})['window']
    selected = next(t['id'] for t in command('tabs', {}) if t['active'])
    tab = command('open', {'url': origin + '/fullscreen'})['id']
    results = []
    panel = None

    def page(target=tab):
        return command('evaluate', {'tab': target, 'expression':
            '({width:innerWidth,height:innerHeight,visible:document.visibilityState,stamp:window.layoutStamp||window.ownedUI?.stamp,fullscreen:Boolean(document.fullscreenElement)})'})

    def settled(fullscreen, html):
        g = command('geometry', {'diagnostics': True})
        overlays = any('Transition' in w['class'] and w['visible'] for w in g['nativeWindows'])
        expected = 2 if panel and not html else 1
        if g['fullscreen'] == fullscreen and g['pageFullscreen'] == html and not overlays and len(g['surfaces']) == expected:
            return g

    def record(label, fullscreen, html):
        g = wait_for(lambda: settled(fullscreen, html))
        wait_for(lambda: page()['visible'] == 'visible')
        state = page()
        assert state['fullscreen'] == html
        if html:
            assert len(g['surfaces']) == 1
            assert state['width'] == g['window']['width'] and state['height'] == g['window']['height']
        results.append({'case': label, 'window': g['window'], 'surfaces': g['surfaces'], 'page': state})
        return g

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

        # A second visible surface is hidden for DOM fullscreen. Restoring it
        # during the native exit used to start a second fullscreen transition.
        url = origin + '/panel'
        catalog = command('miniapps', {'operation': 'add', 'title': 'Fullscreen panel', 'url': url})
        panel = next(app for app in catalog['apps'] if app['url'] == url)
        command('miniapps', {'operation': 'open', 'id': panel['id']})
        stamp = wait_for(lambda: page(panel['tab']).get('stamp'))
        initial = record('panel-open', False, False)
        command('evaluate', {'tab': tab, 'expression': 'document.documentElement.requestFullscreen(); true'})
        full = record('html-hides-panel', True, True)
        cover_fullscreen(command, full['window'])
        record('html-visible-after-occlusion', True, True)
        command('evaluate', {'tab': tab, 'expression': 'document.exitFullscreen(); true'})
        restored = record('html-exit-restores-panel', False, False)
        assert restored['window'] == before
        assert sorted(restored['surfaces'], key=lambda r: r['x']) == sorted(initial['surfaces'], key=lambda r: r['x'])
        wait_for(lambda: page(panel['tab'])['visible'] == 'visible')
        assert page(panel['tab'])['stamp'] == stamp, 'Fullscreen reloaded the panel'
        assert len({row['page']['stamp'] for row in results}) == 1, 'Fullscreen reloaded the document'
        return {'build': command('status', {})['build'], 'cases': results}
    finally:
        command('evaluate', {'tab': tab, 'expression': 'if(document.fullscreenElement)document.exitFullscreen(); true'})
        command('window', {'fullscreen': False})
        wait_for(lambda: settled(False, False))
        if panel:
            command('miniapps', {'operation': 'remove', 'id': panel['id']})
        command('close', {'tab': tab})
        command('activate', {'tab': selected})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path)
    args = parser.parse_args()
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    try:
        with native_test_profile(args.app, foreground=True) as (command, _restart):
            print(json.dumps(check(command, f'http://127.0.0.1:{server.server_port}'), indent=2))
    finally:
        server.shutdown()
        server.server_close()


if __name__ == '__main__':
    main()
