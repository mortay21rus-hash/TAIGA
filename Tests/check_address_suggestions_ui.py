"""Exercise the address panel on the laptop, using TAIGA_TEST_START_INPUT=1."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep

from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        html = b'''<title>Address picker fixture 1</title>
<body style="height:100vh;margin:0" onclick="this.dataset.clicked=1">Fixture</body>'''
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(html)))
        self.end_headers()
        self.wfile.write(html)


def exercise(app, probe, url):
    x, y, width, height = map(float, subprocess.check_output([probe, 'screen']).split())
    assert width >= 1100 and height >= 740
    frame = dict(x=int(x + (width - 1100) / 2), y=int(y + (height - 740) / 2), width=1100, height=740)
    with native_test_profile(app.path, initial_frame=frame) as (command, _):
        pid, = executable_owners(app)

        def geometry():
            return command('geometry', {'diagnostics': True})

        def edit(text):
            main = next(w for w in geometry()['nativeWindows'] if w['main'])
            subprocess.run([probe, str(pid), str(main['number']), 'edit-address', text], check=True, timeout=4)
            sleep(.08)

        def click(px, py):
            command('test_start_input', dict(x=px, y=py, click=True))
            sleep(.15)

        def popup():
            return next((row for row in geometry()['nativeWindows']
                         if row['visible'] and row['class'].endswith('AddressSuggestionsPanel')), None)

        def hidden_after_history():
            sleep(.4)
            return not popup()

        def selected():
            return next(row['id'] for row in command('tabs', {}) if row['active'])

        def click_browser(offset=None):
            window = geometry()['window']
            click(window['width'] * .44, window['height'] - 100 if offset is None else offset)

        def type_matching_query():
            for _ in range(3):
                click_browser(geometry()['chromeHeight'] - 22)
                try:
                    edit('1')
                except subprocess.CalledProcessError as error:
                    if error.returncode != 6:
                        raise
                    sleep(.15)
                    continue
                deadline = monotonic() + 1
                while monotonic() < deadline:
                    if popup():
                        return
                    sleep(.05)
            raise AssertionError('Typing the matching fixture query did not show suggestions')

        def open_new_tab():
            command('window', {'focus': True})
            opened = command('open', {})['id']
            if not geometry()['key']:
                command('window', {'focus': True})
            return opened

        tab = command('open', {'url': url})['id']
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression': 'document.title'}) == 'Address picker fixture 1')
        open_new_tab()
        checks = {'newTabShowsNoPopup': hidden_after_history()}
        type_matching_query()
        g = geometry()
        number = popup()['number']
        checks['suggestionsSpring'] = g['reduceMotion'] or any(p['number'] == number for p in g['panelSprings'])
        sleep(.8)
        edit('Address picker')
        sleep(.22)
        checks['resultsUpdateInPlace'] = popup()['number'] == number and not geometry()['panelSprings']
        edit('')
        checks['suggestionsReturn'] = g['reduceMotion'] or any(
            row['passThrough'] and not row['live'] and .03 < row['scale'] < 1
            for row in geometry()['panelReturns'])
        checks['clearingQueryDismisses'] = hidden_after_history()

        command('activate', {'tab': tab})
        click_browser(geometry()['chromeHeight'] - 22)
        checks['focusOnExistingPageShowsNoPopup'] = hidden_after_history()
        type_matching_query()
        click_browser()
        checks['outsideClickDismisses'] = hidden_after_history()
        checks['outsideClickReachesPage'] = command('evaluate', {
            'tab': tab, 'expression': 'document.body.dataset.clicked === "1"',
        })

        open_new_tab()
        type_matching_query()
        edit(' ')
        checks['whitespaceDismisses'] = hidden_after_history()
        type_matching_query()
        row = popup()['frame']
        parent = geometry()['window']
        click(row['x'] - parent['x'] + row['width'] * .44,
              parent['y'] + parent['height'] - row['y'] - row['height'] + 20)
        checks['clickingSuggestionSwitchesToOpenTab'] = hidden_after_history() and selected() == tab
        return {'build': command('status', {})['build'], **checks}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-address-input-') as directory:
        source = Path(__file__).parent / 'fixtures/StartInteraction.swift'
        probe = Path(directory) / 'probe'
        subprocess.run(['xcrun', 'swiftc', str(source), '-o', str(probe)], check=True)
        with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                result = exercise(inspect_app(args.app), probe, f'http://127.0.0.1:{server.server_port}/picker')
            finally:
                server.shutdown()
    print(json.dumps(result), flush=True)
    assert all(result.values()), result
