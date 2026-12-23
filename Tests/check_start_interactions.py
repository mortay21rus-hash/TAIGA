"""Run with the isolated Development build made using TAIGA_TEST_START_INPUT=1."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import sleep
from uuid import uuid4

from check_panel_layout import Fixture
from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


def check(app, probe, origin, captures):
    resources = app.path / 'Contents' / 'Resources'
    expected = {season + '-' + light for season in ('spring', 'summer', 'autumn', 'winter')
                for light in ('dawn', 'day', 'evening', 'night')}
    expected.update(('lagoon', 'silk', 'orbit', 'dunes'))
    assert {p.stem for p in (resources / 'Wallpapers').glob('*.jpg')} == expected
    assert not (resources / 'wallpaper.jpg').exists()
    x, y, width, height = map(float, subprocess.check_output([probe, 'screen']).split())
    assert width >= 1200 and height >= 760, 'Use the built-in display at 1200 x 760 or larger'

    def seed(profile):
        tiles = [dict(id=str(uuid4()), url=origin + '/tile', title='Fixture', pinned=True)]
        (profile / 'start-tiles-agent.json').write_text(json.dumps(tiles))
        (profile / 'preferences.json').write_text(json.dumps(dict(theme='light', autoTranslate=False)))

    frame = dict(x=int(x + (width - 1200) / 2), y=int(y + (height - 760) / 2), width=1200, height=760)
    with native_test_profile(app.path, prepare_profile=seed, initial_frame=frame) as (command, restart):
        def window(settings=False):
            windows = command('geometry', {'diagnostics': True})['nativeWindows']
            w = next(w for w in windows if w['visible'] and not w['ownedSurface']
                     and (not w['main'] and w['class'] == 'NSWindow' if settings else w['main']))
            f = w['frame']
            assert x <= f['x'] and f['x'] + f['width'] <= x + width, (x, y, width, height, f)
            assert y <= f['y'] and f['y'] + f['height'] <= y + height + 1
            return w

        def invoke(action, *params):
            pid, = executable_owners(app)
            return subprocess.check_output([probe, str(pid), str(window()['number']), action, *map(str, params)],
                                           timeout=6)

        def controls():
            return json.loads(invoke('controls'))

        def send(action, px, py):
            window()
            command('test_start_input', dict(x=px, y=py, click=action == 'click'))
            sleep(.15)

        def capture(name, settings=False):
            if captures:
                captures.mkdir(parents=True, exist_ok=True)
                sleep(.65)
                subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-a', '-l', str(window(settings)['number']),
                                captures / (name + '.png')], check=True, timeout=8)

        def identify(name):
            return next((e for e in controls() if name in (e['id'], e['name'], e['title'])), None)

        assert window()['frame']['width'] == 1200
        defaults = command('settings', {})['clock']
        capture('start')
        search = wait_for(lambda: identify('start.search'))
        center_x = search['x'] + search['width'] / 2
        center_y = search['y'] + search['height'] / 2
        points = [(-316, 0), (316, 0), (0, -21), (165, 21), (0, 0)]
        for dx, dy in points:
            send('click', 255, 58)
            assert not identify('start.search')['focused']
            send('click', center_x + dx, center_y + dy)
            assert identify('start.search')['focused'], (dx, dy)
        capture('focused')

        def search_empty():
            return wait_for(lambda: identify('start.search'))['empty']

        original = next(t['id'] for t in command('tabs', {}) if t['active'])
        invoke('edit-start', 'тестовый запрос')
        assert not search_empty()
        other = command('open', {'background': True})['id']
        assert not search_empty(), 'Opening a background tab discarded active input'
        command('activate', {'tab': other})
        switched_empty = search_empty()
        command('activate', {'tab': original})
        returned_empty = search_empty()
        target = origin + '/search?q=taiga'
        send('click', center_x, center_y)
        invoke('edit-start', target)
        assert not search_empty()
        command('test_start_input', dict(x=0, y=0, click=False, submit=True))
        wait_for(lambda: any(t['id'] == original and t['url'] == target for t in command('tabs', {})))
        command('open', {})
        submitted_empty = search_empty()
        assert switched_empty and returned_empty and submitted_empty, (switched_empty, returned_empty, submitted_empty)
        capture('after-search')

        add = identify('Добавить сайт')
        send('click', add['x'] + add['width'] - 11, add['y'] + add['height'] - 11)
        wait_for(lambda: identify('Отмена'))
        invoke('cancel')
        wait_for(lambda: not identify('Отмена'))
        sleep(.25)
        tile = identify('Fixture')
        assert tile and tile['width'] >= 125 and tile['height'] >= 90, tile
        tile_point = tile['x'] + 10, tile['y'] + 11
        send('click', *tile_point)
        wait_for(lambda: any(t['url'] == origin + '/tile' and t['active'] for t in command('tabs', {})))
        command('open', {'url': 'taiga://newtab'})
        clock = wait_for(lambda: identify('start.clock'))
        send('click', clock['x'] + clock['width'] / 2, clock['y'] + clock['height'] / 2)
        wait_for(lambda: len([e for e in controls() if e['role'] == 'AXSlider']) == 3)
        invoke('frost')
        wait_for(lambda: len([e for e in controls() if e['role'] == 'AXSlider']) == 4)
        separate = command('settings', {})
        assert not separate['clockUsesPageFrost']
        assert separate['clock']['transparency'] == 100 - separate['startPageFrost']
        invoke('frost')
        wait_for(lambda: command('settings', {})['clockUsesPageFrost'])
        send('click', 255, 58)
        wait_for(lambda: all(e['role'] != 'AXSlider' for e in controls()))
        for face, weight, scale, transparency, glass in [
            ('rounded', 'bold', 150, 0, 100), ('serif', 'regular', 110, 30, 0),
            ('monospaced', 'bold', 130, 15, 85)]:
            style = dict(font=face, weight=weight, width=scale, transparency=transparency, glass=glass)
            assert command('settings', {'clock': style})['clock'] == style
            capture(face)
        style = dict(font='rounded', weight='bold', width=108, transparency=100, glass=100)
        patch = dict(clock=style, theme='dark', shade=0.0, wallpaperSeason='winter', wallpaperPreset='day')
        for frost in (0, 35, 100):
            patch['startPageFrost'] = frost
            assert command('settings', patch)['startPageFrost'] == frost
            capture(f'frost-{frost}')
        assert command('settings', {'clockUsesPageFrost': False})['clock'] == style
        capture('independent')
        command('settings', {'clockUsesPageFrost': True, 'startPageFrost': 0})
        for name in ('silk', 'orbit', 'night'):
            assert command('settings', {'wallpaperPreset': name})['wallpaperPreset'] == name
            capture(name)
        clock = wait_for(lambda: identify('start.clock'))
        send('click', clock['x'] + clock['width'] / 2, clock['y'] + clock['height'] / 2)
        wait_for(lambda: len([e for e in controls() if e['role'] == 'AXSlider']) == 3)
        send('click', 255, 58)
        wait_for(lambda: all(e['role'] != 'AXSlider' for e in controls()))
        command('settings', {'operation': 'show', 'section': 'appearance'})
        capture('settings', settings=True)
        for preset in ('silk', 'evening', 'night'):
            wait_for(lambda: identify('wallpaper.' + preset))
            invoke('choose-' + preset)
            wait_for(lambda: command('settings', {})['wallpaperPreset'] == preset)
        invoke('spring')
        wait_for(lambda: command('settings', {})['wallpaperSeason'] == 'spring')
        assert command('settings', {})['wallpaperPreset'] == 'night'
        assert identify('wallpaper.automatic'), [(e['role'], e['id'], e['name'], e['title']) for e in controls()
                                                 if e['role'] in ('AXSwitch', 'AXCheckBox') or 'wallpaper' in e['id']]
        invoke('auto')
        wait_for(lambda: command('settings', {})['wallpaperPreset'] == 'automatic')
        invoke('winter')
        wait_for(lambda: command('settings', {})['wallpaperSeason'] == 'winter')
        invoke('choose-night')
        wait_for(lambda: command('settings', {})['wallpaperPreset'] == 'night')
        command('settings', {'operation': 'hide'})
        restart()
        restored = command('settings', {})
        assert restored['clock'] == style and restored['startPageFrost'] == 0
        assert restored['wallpaperPreset'] == 'night' and restored['wallpaperSeason'] == 'winter'
        window()
        clock = wait_for(lambda: identify('start.clock'))
        send('click', clock['x'] + clock['width'] / 2, clock['y'] + clock['height'] / 2)
        wait_for(lambda: identify('Сбросить настройки часов'))
        invoke('reset')
        wait_for(lambda: command('settings', {})['clock'] == defaults)
        assert command('settings', {})['startPageFrost'] == 0
        send('click', 255, 58)

        def tabs():
            return command('tabs', {})

        def selected():
            return next(t['id'] for t in tabs() if t['active'])

        def close_buttons():
            return [e['x'] for e in controls() if e['id'] == 'xmark' and e['y'] < 68]

        command('tabs', {'operation': 'pin', 'tab': tabs()[0]['id'], 'pinned': True})
        # With one pin, cross 96 pt, the reported 93.5 pt and the 54 pt edge.
        for count, window_width in ((10, 1200), (11, 1200), (11, 1181), (14, 1200), (18, 1190)):
            while len(tabs()) < count:
                command('open', {'background': True})
            command('window', {'width': window_width})
            send('move', 147, 18)
            buttons = sorted(close_buttons())
            assert len(buttons) == count - 1 and buttons[0] > 168, (count, window_width, buttons)
            if window_width == 1181:
                capture('narrow')
            if window_width != 1200:
                before, active = tabs(), selected()
                send('click', buttons[-1] + 12, 18)
                assert [t['id'] for t in tabs()] == [t['id'] for t in before[:-1]]
                assert selected() == active
        command('window', {'width': 1200})
        for _ in range(27 - len(tabs())):
            command('open', {'background': True})
        assert command('geometry', {})['chromeHeight'] == 80
        command('window', {'focus': True})
        send('move', 147, 18)
        assert not close_buttons()
        capture('pin')
        before = tabs()
        send('move', 222, 18)
        assert close_buttons() == [224]
        capture('hover')
        send('click', 218, 18)
        assert selected() == before[2]['id'] and len(tabs()) == 27
        send('move', 261, 18)
        assert close_buttons() == [262]
        send('click', 270, 18)
        assert [t['id'] for t in tabs()] == [t['id'] for i, t in enumerate(before) if i != 3]
        assert selected() == before[2]['id'] and tabs()[0]['pinned']
        command('settings', {'tabWrapMode': 'compact'})
        while len(tabs()) < 28:
            command('open', {'background': True})
        assert command('geometry', {})['chromeHeight'] == 112
        before = tabs()
        send('move', 22, 50)
        assert close_buttons() == [26]
        capture('wrapped')
        send('click', 34, 50)
        assert [t['id'] for t in tabs()] == [t['id'] for t in before[:-1]]
        return dict(build=command('status', {})['build'], searchClicks=len(points), searchReset=True, narrowClose=True,
                    tileEdge=True, addTileEdge=True, clockReset=True,
                    persisted=True, independentFrost=True, wallpaperRestored=True, seasonalControls=True, fonts=4, iconSelect=True, closeWithoutActivation=True, wrappedClose=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--captures', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        probe = Path(tmp) / 'probe'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).parent / 'fixtures/StartInteraction.swift',
                        '-o', probe], check=True)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            print(json.dumps(check(inspect_app(args.app), probe, f'http://127.0.0.1:{server.server_port}', args.captures)))
        finally:
            server.shutdown()
