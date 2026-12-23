"""Exercise both horizontal tab modes in a signed, disposable Development profile."""
import argparse
from base64 import b64encode
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from threading import Thread
from time import sleep
from uuid import uuid4

from check_panel_layout import Fixture
from check_webrtc import native_test_profile, wait_for


def check(app, origin, captures=None):
    icons = sorted((Path(__file__).resolve().parents[1] / 'Resources/MiniApps').glob('*.png'))
    saved = [dict(id=str(uuid4()), url=f'{origin}/{i}', title=f'{i + 1} Сайт', pinned=i < 2,
                  favicon=b64encode(icons[i % len(icons)].read_bytes()).decode()) for i in range(19)]
    selected = saved[5]['id']

    def prepare(profile):
        (profile / 'session-agent.json').write_text(json.dumps(dict(tabs=saved, selected=selected)))
        (profile / 'preferences.json').write_text(json.dumps(dict(theme='light', autoTranslate=False)))

    with native_test_profile(app, prepare_profile=prepare, foreground=True) as (command, restart):
        def capture(name, settings=False):
            if not captures:
                return
            captures.mkdir(parents=True, exist_ok=True)
            sleep(.4)
            windows = command('geometry', {'diagnostics': True})['nativeWindows']
            window = next(w for w in windows if w['visible'] and not w['ownedSurface']
                          and (not w['main'] and w['class'] == 'NSWindow' if settings else w['main']))
            subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-a', '-l', str(window['number']),
                            captures / (name + '.png')], check=True, timeout=10)

        def viewport():
            return command('evaluate', {'tab': selected, 'expression':
                'window.layoutStamp && ({stamp:layoutStamp,height:innerHeight})'})

        states = []

        def observe(label, expected, width=None):
            if width:
                command('window', dict(width=width, height=660, focus=True))
            geometry = command('geometry', {})
            assert geometry['chromeHeight'] == expected, (label, geometry['chromeHeight'])
            if width:
                assert geometry['window']['width'] == width
            height = geometry['window']['height'] - expected
            try:
                wait_for(lambda: viewport() == dict(stamp=stamp, height=height))
            except TimeoutError:
                raise AssertionError((label, height, viewport(), command('geometry', {})['surfaces']))
            states.append(label)

        assert command('settings', {})['tabWrapMode'] == 'expand'
        assert len(command('tabs', {})) == 19
        stamp = wait_for(viewport)['stamp']
        observe('one row at minimum width', 80, 888)
        capture('minimum')
        observe('one row with titles', 80, 1200)
        capture('single')
        observe('resize below minimum', 112, 887)
        observe('resize back', 80, 900)
        extra = command('open', {'background': True})['id']
        observe('wrap on opening tab 20', 112)
        capture('expanded')
        command('settings', {'tabWrapMode': 'compact'})
        observe('switch to compact', 112)
        capture('compact')
        command('settings', {'operation': 'show', 'section': 'tabs'})
        capture('settings', settings=True)
        command('settings', {'operation': 'hide'})
        command('settings', {'showBookmarks': True})
        observe('bookmarks', 136)
        command('settings', {'sidebar': True})
        observe('vertical tabs', 104)
        command('settings', {'sidebar': False, 'showBookmarks': False})
        observe('horizontal tabs again', 112)
        before = command('tabs', {})
        restart()
        assert command('settings', {})['tabWrapMode'] == 'compact'
        identity = lambda tabs: [(t['id'], t['index'], t['pinned'], t['active']) for t in tabs]
        assert identity(command('tabs', {})) == identity(before)
        stamp = wait_for(viewport)['stamp']
        observe('restored compact session', 112, 900)
        command('close', {'tab': extra})
        observe('return to single row on close', 80)
        group = command('groups', {'operation': 'create', 'title': 'QA', 'color': 'green'})['groups'][0]['id']
        command('groups', {'operation': 'move_tab', 'id': group, 'tab': saved[-1]['id']})
        command('open', {'background': True})
        observe('hidden group excluded', 80)
        command('tabs', {'operation': 'pin', 'tab': saved[-1]['id'], 'pinned': True})
        observe('pinned tab visible in all groups', 112)
        for _ in range(32):
            last = command('open', {'background': True})['id']
        observe('scrollable overflow', 112)
        command('activate', {'tab': last})
        capture('scrolled')
        command('activate', {'tab': selected})
        command('settings', {'tabWrapMode': 'expand'})
        observe('return to selected page', 112)
        operations = [('migration', op) for op in ('preview_tabs', 'preview_closed_tabs', 'preview_history',
                      'preview_downloads', 'preview_translation_rules')]
        operations += [('start_tiles', 'preview'), ('site_zoom', 'preview'), ('import_extensions', None)]
        for action, operation in operations:
            try:
                command(action, {'operation': operation} if operation else {})
            except RuntimeError as error:
                assert 'абсолютный путь' in str(error), str(error)
            else:
                raise AssertionError(f'No source selected for {action} {operation}')
        return {'build': command('status', {})['build'], 'cases': states,
                'noImplicitImport': len(operations), 'selectionAndPinsRestored': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--captures', type=Path)
    args = parser.parse_args()
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    try:
        print(json.dumps(check(args.app, f'http://127.0.0.1:{server.server_port}', args.captures), indent=2))
    finally:
        server.shutdown()
        server.server_close()
