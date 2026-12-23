"""Verify live return paths on the built-in screen in a disposable Development profile."""
import argparse
from http.server import ThreadingHTTPServer
import json
from math import hypot
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep

from check_panel_layout import Fixture
from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


def check(app, probe, url, input_events):
    x, y, width, height = map(float, subprocess.check_output([probe, 'screen']).split())
    assert width >= 1200 and height >= 760
    frame = dict(x=int(x + (width - 1200) / 2), y=int(y + (height - 760) / 2), width=1200, height=760)

    def seed(folder):
        apps = [dict(id=i, title=i.title(), url=f'{url}/{i}') for i in ('first', 'second')]
        (folder / 'miniapps-agent.json').write_text(json.dumps(dict(version=1, apps=apps, assistantID='first')))

    with native_test_profile(app.path, initial_frame=frame, prepare_profile=seed) as (command, _):
        pid, = executable_owners(app)

        def geometry():
            state = command('geometry', dict(diagnostics=True))
            for w in state['nativeWindows']:
                if w['visible']:
                    rect = w['frame']
                    assert x <= rect['x'] and rect['x'] + rect['width'] <= x + width + 1, rect
                    assert y <= rect['y'] and rect['y'] + rect['height'] <= y + height + 1, rect
            return state

        main = next(w for w in geometry()['nativeWindows'] if w['main'])

        def press(name):
            return subprocess.check_output([probe, str(pid), str(main['number']), name], timeout=6)

        def popups():
            return [w for w in geometry()['nativeWindows'] if 'popover' in w['class'].lower() and w['visible']]

        def evaluate(tab, expression):
            return command('evaluate', dict(tab=tab, expression=expression))

        page = command('open', dict(url=url + '/main'))['id']
        wait_for(lambda: evaluate(page, 'Boolean(window.layoutStamp)'))
        evaluate(page, 'document.body.style.height="100vh"; document.body.onclick = () => document.body.dataset.clicked = "yes"; true')
        controls = json.loads(press('controls'))
        reduced = geometry()['reduceMotion']
        checked = []

        def returning(button, live=False):
            control = next(a for a in controls if a['id'] == button)
            tx = frame['x'] + control['x'] + control['width'] / 2
            ty = frame['y'] + frame['height'] - control['y'] - control['height'] / 2
            points = []
            until = monotonic() + .55
            while monotonic() < until:
                samples = [v for v in geometry()['panelReturns'] if v['live'] == live]
                if not samples and points:
                    break
                for sample in samples:
                    assert sample['passThrough'] and not reduced
                    points.append((sample['scale'], hypot(tx - sample['x'], ty - sample['y'])))
                sleep(.009)
            if not reduced:
                assert len(points) >= 3, (button, points)
                assert points[0][0] > points[-1][0] and points[-1][0] < .20, (button, points)
                assert points[-1][1] < max(12, points[0][1] * .32), (button, points)
            assert not geometry()['panelReturns']
            checked.append(button)

        def menu(button, close=None):
            press(button)
            wait_for(popups)
            sleep(.56)
            if close:
                close()
            else:
                press(button)
            returning(button)
            assert not popups(), button

        for button in ['toolbar.profile', 'toolbar.tools', 'miniapps.theme',
                       'library.toolbar.downloads', 'library.rail.history']:
            menu(button)
        if input_events:
            menu('library.toolbar.history',
                 lambda: command('test_start_input', dict(x=0, y=0, click=False, escape=True)))
            menu('library.rail.downloads',
                 lambda: command('test_start_input', dict(x=850, y=620, click=True)))
            assert evaluate(page, 'document.body.dataset.clicked === "yes"')

        first, second = command('miniapps', {})['apps']
        left = 'miniapps.app.first'
        right = 'miniapps.assistant'
        press(left)
        tab = first['tab']
        wait_for(lambda: evaluate(tab, 'Boolean(window.layoutStamp)'))
        evaluate(tab, '''document.body.style.height="3600px";
                         const field = document.createElement("input");
                         document.body.append(field); field.value="draft"; scrollTo(0, 140); true''')
        sleep(.6)
        snapshot = '[window.layoutStamp, document.querySelector("input").value, innerWidth, innerHeight, scrollY]'
        expected = evaluate(tab, snapshot)
        assert expected[1] == 'draft' and expected[4] > 0
        press(left)
        returning(left, live=True)
        assert len(geometry()['surfaces']) == 1
        press(right)
        wait_for(lambda: len(geometry()['surfaces']) == 2)
        sleep(.6)
        assert evaluate(tab, snapshot) == expected
        press(right)
        returning(right, live=True)
        press(left)
        sleep(.5)
        press('miniapps.app.second')
        returning(left, live=True)
        wait_for(lambda: evaluate(second['tab'], 'Boolean(window.layoutStamp)'))
        press(left)
        returning('miniapps.app.second', live=True)
        press(left)
        sleep(.05)
        press(left)
        sleep(.64)
        assert len(geometry()['surfaces']) == 2 and not geometry()['panelReturns']
        assert evaluate(tab, snapshot) == expected
        press('miniapps.toggleRail')
        returning('miniapps.toggleRail', live=True)
        wait_for(lambda: len(geometry()['surfaces']) == 1)
        return dict(build=command('status', {})['build'], display='built-in', buttons=checked,
                    keyboardAndOutsideClick=input_events, repeatAndSwitch=True,
                    retainedDocument=True, retainedViewport=True, retainedDraft=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--input-events', action='store_true', help='Requires TAIGA_TEST_START_INPUT=1')
    args = parser.parse_args()
    with TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        probe = Path(tmp) / 'probe'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).parent / 'fixtures/StartInteraction.swift',
                        '-o', probe], check=True)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            print(json.dumps(check(inspect_app(args.app), probe, f'http://127.0.0.1:{server.server_port}',
                                   args.input_events)))
        finally:
            server.shutdown()
