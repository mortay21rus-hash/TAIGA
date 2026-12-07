"""Exercise idle tab release during an owned, deliberately slow native download."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event, Thread

from check_webrtc import native_command, wait_for

PAYLOAD = b'TAIGA local download memory fixture\n' * 150_000
FIRST_CHUNK = 768 * 1024
FILENAME = 'taiga-memory-download-fixture.bin'


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path in ('/source', '/unrelated'):
            body = b'<!doctype html><html lang="ru"><title>Owned download memory fixture</title>'
            if self.path == '/source':
                body += f'<a href="/{FILENAME}" download>Download</a>'.encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path != '/' + FILENAME:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Disposition', f'attachment; filename="{FILENAME}"')
        self.send_header('Content-Length', str(len(PAYLOAD)))
        self.end_headers()
        try:
            self.wfile.write(PAYLOAD[:FIRST_CHUNK])
            self.wfile.flush()
            self.server.release.wait(40)
            self.wfile.write(PAYLOAD[FIRST_CHUNK:])
        except (BrokenPipeError, ConnectionResetError):
            pass


def exercise(command, server, directory):
    original = command('tabs', {})
    selected, = [row['id'] for row in original if row['active']]
    base = f'http://127.0.0.1:{server.server_port}'
    owned = []
    context = None
    source = None

    def row(tab):
        return next((entry for entry in command('tabs', {}) if entry['id'] == tab), None)

    def cdp(tab, method, params=None):
        return command('cdp', {'tab': tab, 'method': method, 'params': params or {}})

    def downloads():
        return [item for item in command('downloads', {}) if item['name'] == FILENAME]

    def trim(tab):
        result, = command('memory', {'operation': 'trim', 'tab': tab})['results']
        return result['action']

    def open_page(path):
        tab = command('open', {'url': base + path})['id']
        owned.append(tab)
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression':
            "document.title === 'Owned download memory fixture' && document.readyState === 'complete'"}))
        return tab

    try:
        assert not downloads()
        unrelated = open_page('/unrelated')
        source = open_page('/source')
        browser_context = cdp(source, 'Target.getTargetInfo')['targetInfo']['browserContextId']
        cdp(source, 'Browser.setDownloadBehavior', {
            'behavior': 'allow', 'browserContextId': browser_context, 'downloadPath': str(directory),
        })
        context = browser_context
        assert command('evaluate', {'tab': source, 'expression': "document.querySelector('a').click();true"})
        first = wait_for(lambda: next((item for item in downloads()
                                      if 0 < item['percent'] < 100 and item['path']
                                      and not item['cancelled'] and not item['complete']), None))
        command('activate', {'tab': selected})
        origin_action = trim(source)
        unrelated_action = trim(unrelated)
        print(json.dumps({'build': command('status', {})['build'],
                          'origin': origin_action, 'unrelated': unrelated_action}), flush=True)
        assert origin_action == 'protected' and row(source)['live']
        assert unrelated_action == 'suspension_requested', 'An unrelated idle tab stayed protected during a download'
        wait_for(lambda: row(unrelated) and not row(unrelated)['live'])
        active, = downloads()
        assert active['id'] == first['id'] and not any(active.get(key) for key in ('complete', 'cancelled', 'interrupted'))
        server.release.set()
        done = wait_for(lambda: next((item for item in downloads() if item['complete']), None))
        assert done['id'] == first['id']
        path = Path(done['path'])
        assert path.parent.resolve() == directory and sha256(path.read_bytes()).digest() == sha256(PAYLOAD).digest()
        command('activate', {'tab': unrelated})
        wait_for(lambda: row(unrelated) and row(unrelated)['live'] and not row(unrelated)['loading'])
        assert row(unrelated)['url'] == base + '/unrelated'
        print(json.dumps({'sameDownload': True, 'sha256Match': True, 'unrelatedRestored': True}), flush=True)
    finally:
        server.release.set()
        if source and context:
            cdp(source, 'Browser.setDownloadBehavior', {'behavior': 'default', 'browserContextId': context})
        for tab in reversed(owned):
            command('close', {'tab': tab})
            wait_for(lambda: row(tab) is None)
        command('activate', {'tab': selected})
        assert command('tabs', {}) == original


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--profile', choices=('personal', 'agent'), default='personal')
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-download-memory-') as temporary:
        with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            server.release = Event()
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                with native_command(args.app) as command:
                    command('profile', {'profile': args.profile})
                    wait_for(lambda: command('status', {})['profile'] == args.profile
                             and command('extensions', {})['available'])
                    exercise(command, server, Path(temporary).resolve())
            finally:
                server.release.set()
                server.shutdown()


if __name__ == '__main__':
    main()
