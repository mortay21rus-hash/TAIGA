"""Measure the tab bar and mini-app rail of a disposable signed Development window."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from time import sleep
from urllib.parse import quote

from check_webrtc import native_test_profile, wait_for


def check(app, captures, probe):
    x, y, width, height = map(float, subprocess.check_output([probe, 'screen']).split())
    assert width >= 1000 and height >= 720
    frame = dict(x=int(x + (width - 1000) / 2), y=int(y + (height - 720) / 2), width=1000, height=720)
    captures.mkdir(parents=True, exist_ok=True)
    colors = {}
    with native_test_profile(app, initial_frame=frame) as (command, restart):
        def geometry():
            return command('geometry', {'diagnostics': True})

        def capture(name, settings=False):
            sleep(.6)
            window = next(w for w in geometry()['nativeWindows'] if w['visible'] and not w['ownedSurface']
                          and (not w['main'] and w['class'] == 'NSWindow' if settings else w['main']))
            f = window['frame']
            assert x <= f['x'] and f['x'] + f['width'] <= x + width + 1, f
            assert y <= f['y'] and f['y'] + f['height'] <= y + height + 1, f
            path = captures / (name + '.png')
            subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-a', '-l', str(window['number']), path],
                           check=True, timeout=10)
            if settings:
                return
            # Strip, rail, navigation bar and address field, sampled in sRGB.
            colors[name] = json.loads(subprocess.check_output([
                probe, 'sample-panel', path, '1000', '720', '680', '18', '6', '370',
                '110', '39', '300', '47']))

        assert not command('settings', {})['blurPanels']
        command('settings', {'theme': 'light', 'autoTranslate': False})
        command('window', {'focus': True, 'width': 1000, 'height': 720})
        command('miniapps', {'operation': 'settings', 'showRail': True})
        capture('start')
        command('settings', {'blurPanels': True})
        assert geometry()['toolbarBackdrop']['source'] == 'wallpaper'
        capture('start-blur')
        command('settings', {'blurPanels': False})
        html = ('<!doctype html><title>Panel test</title><body style="margin:0;height:5000px;'
                'background:linear-gradient(90deg,red 35%,blue 35%)">')
        tab = command('open', {'url': 'data:text/html,' + quote(html)})['id']
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression': 'document.title'}) == 'Panel test')
        def document_state():
            return command('evaluate', {'tab': tab, 'expression':
                '[performance.timeOrigin,innerWidth,innerHeight,matchMedia("(prefers-color-scheme: light)").matches]'})

        initial = document_state()
        assert initial[-1]
        for theme in ['light', 'dark']:
            command('settings', {'theme': theme, 'blurPanels': False})
            assert geometry()['toolbarBackdrop']['source'] == 'solid'
            capture(theme)
            command('window', {'focus': True})
            command('settings', {'blurPanels': True})
            try:
                wait_for(lambda: geometry()['toolbarBackdrop']['hasPageImage'])
            except TimeoutError:
                state = geometry()
                raise AssertionError((theme, state['toolbarBackdrop'],
                                      next(w['occluded'] for w in state['nativeWindows'] if w['main'])))
            capture(theme + '-blur')
            assert document_state() == initial
        for style in ('pastel', 'bright', 'solid', 'contrast'):
            theme = style + '-blue'
            command('settings', dict(theme=theme, blurPanels=False))
            capture(theme)
            assert document_state() == initial
        command('settings', dict(theme='dark', blurPanels=True))
        command('settings', {'operation': 'show', 'section': 'appearance'})
        capture('appearance', settings=True)
        command('settings', {'operation': 'hide'})
        command('settings', {'operation': 'show', 'section': 'data'})
        capture('import', settings=True)
        command('settings', {'operation': 'hide'})
        restart()
        prefs = command('settings', {})
        assert prefs['blurPanels'] and prefs['theme'] == 'dark'
    print(json.dumps(colors))
    assert colors['start'] == colors['light'] and colors['start-blur'] != colors['start'], colors
    for theme, strip, bar, field in [
        ('light', 'ceccce', 'ffffff', 'f2f2f2'), ('dark', '242630', '46464f', '32333d'),
        ('pastel-blue', 'd1e5fb', 'ffffff', 'f4f4f4'), ('bright-blue', '4893eb', 'ffffff', 'f4f4f4'),
        ('solid-blue', '2e71c1', '4893eb', '4185d6'), ('contrast-blue', '2b2b2b', '4893eb', '4185d6')
    ]:
        for i, expected in enumerate((strip, bar, bar, field)):
            tolerance = 13 if theme == 'light' and i == 0 else 4
            assert all(abs(a - b) <= tolerance for a, b in zip(colors[theme][i], bytes.fromhex(expected))), (theme, i, colors)
    for theme in ('light', 'dark'):
        top, rail, navigation, field = colors[theme + '-blur']
        assert navigation != colors[theme][2] and field == colors[theme][3]
        # Both regions must contain the red and blue of the full scene. A transparent
        # average would leave only the local color in each part of the window.
        assert all(min(r, b) - g > 7 for r, g, b in (top, rail)), colors
        assert max(abs(a - b) for a, b in zip(top, rail)) < 65, colors


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--captures', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as temporary:
        probe = Path(temporary) / 'probe'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).parent / 'fixtures/StartInteraction.swift',
                        '-o', probe], check=True)
        check(args.app, args.captures or Path(temporary), probe)
