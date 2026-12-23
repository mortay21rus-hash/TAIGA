"""Verify the document's initial color scheme and the actual unpainted canvas."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread

from check_webrtc import native_test_profile, wait_for


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == '/hint':
            body = self.headers.get('Sec-CH-Prefers-Color-Scheme', '').encode()
            self.send_response(200)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        body = b'''<!doctype html><title>Page appearance</title>
        <script>
        window.firstLight = matchMedia('(prefers-color-scheme: light)').matches
        window.stamp = crypto.randomUUID()
        </script>
        <style>
        body { color:#0d0d0d }
        @media (prefers-color-scheme: dark) { body { color:white } }
        aside { background:#192536; color:white }
        </style>
        <main>Text on the default page canvas</main>
        <aside>Explicit site colors</aside><iframe srcdoc="<p>Embedded page</p>"></iframe>'''
        self.send_response(200)
        self.send_header('Accept-CH', 'Sec-CH-Prefers-Color-Scheme')
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def saved_dark_profile(profile):
    # A previous explicit Chromium theme takes precedence over the OS default.
    path = profile / 'Chromium/agent/Preferences'
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({'browser': {'theme': {'color_scheme2': 2}}}))


def canvas_pixel(command):
    # Page.captureScreenshot omits the native background behind transparent pages.
    # Only capture the embedded page window of this disposable profile.
    windows = command('geometry', {'diagnostics': True})['nativeWindows']
    surface, = [w['number'] for w in windows if w['ownedSurface'] and w['visible']]
    with TemporaryDirectory() as folder:
        image = Path(folder) / 'page.png'
        subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-a', '-l', str(surface), image],
                       check=True, timeout=10)
        pixel = subprocess.run(['ffmpeg', '-v', 'error', '-i', image, '-vf', 'crop=1:1:iw/2:ih/2',
                                '-frames:v', '1', '-pix_fmt', 'rgba', '-f', 'rawvideo', 'pipe:1'],
                               capture_output=True, timeout=20, check=True).stdout
    return list(pixel)


def sample(command, tab):
    expression = '''document.readyState === 'complete' && window.stamp && ({
        stamp, firstLight, light:matchMedia('(prefers-color-scheme: light)').matches,
        frameLight:frames[0].matchMedia('(prefers-color-scheme: light)').matches,
        text:getComputedStyle(document.body).color,
        panel:getComputedStyle(document.querySelector('aside')).backgroundColor
    })'''
    state = wait_for(lambda: command('evaluate', {'tab': tab, 'expression': expression}))
    state['hint'] = command('evaluate', {'tab': tab, 'expression': "fetch('/hint').then(r => r.text())"})
    return state


def check(command, url):
    command('settings', {'theme': 'dark', 'autoTranslate': False})
    history = command('open', {'url': 'taiga://history/'})['id']

    def history_theme():
        return command('evaluate', {'tab': history, 'expression':
            'getComputedStyle(document.documentElement).colorScheme'})

    wait_for(lambda: history_theme() == 'dark')
    tab = command('open', {'url': url})['id']
    results = {}
    for theme in ('dark', 'light', 'system', 'dark'):
        assert command('settings', {'theme': theme})['theme'] == theme
        if theme != 'system':
            wait_for(lambda: history_theme() == theme)
        state = sample(command, tab)
        state['canvas'] = canvas_pixel(command)
        assert state['firstLight'] and state['light'] and state['frameLight'], (theme, state)
        assert state['hint'] == 'light', state
        assert state['canvas'] == [255, 255, 255, 255], (theme, state)
        assert state['text'] == 'rgb(13, 13, 13)' and state['panel'] == 'rgb(25, 37, 54)', state
        assert not results or state == results['dark'], 'Theme switch changed or reloaded the page'
        results[theme] = state

    child = command('private_windows', {'operation': 'open'})

    def private(action, params):
        return command('private_windows', {'operation': 'command', 'id': child['id'],
                                           'command': {'action': action, **params}})

    try:
        private_tab = private('open', {'url': url})['id']
        state = sample(private, private_tab)
        state['canvas'] = canvas_pixel(private)
        assert state == {**results['dark'], 'stamp': state['stamp']}, state
    finally:
        command('private_windows', {'operation': 'close', 'id': child['id']})
        wait_for(lambda: not Path(child['directory']).exists())
    return {'build': command('status', {})['build'], 'themes': list(results),
            'private': True, 'sameDocument': True, 'canvas': state['canvas']}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, prepare_profile=saved_dark_profile, foreground=True) as (command, _):
                result = check(command, f'http://127.0.0.1:{server.server_port}/')
        finally:
            server.shutdown()
    print(json.dumps(result))
