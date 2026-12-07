"""Verify content scripts in a new native profile under macOS temporary storage."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

from check_media_playback import wait_until
from check_webrtc import native_test_profile


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        body = b'<!doctype html><title>TAIGA extension fixture</title>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(command, package, address, restart=None):
    browser = command('status', {})
    assert browser['profile'] == 'agent'
    tab = command('open', {'url': address})['id']

    def evaluate(expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    try:
        wait_until(lambda: evaluate('document.title === "TAIGA extension fixture"'))
        extension = command('cdp', {'tab': tab, 'method': 'Extensions.loadUnpacked',
                                    'params': {'path': str(package)}})['id']
        assert any(row['id'] == extension and row['enabled']
                   for row in command('extensions', {})['extensions'])
        command('navigate', {'tab': tab, 'url': address + '?fresh=1'})
        wait_until(lambda: evaluate('location.search === "?fresh=1" && document.readyState === "complete"'))
        try:
            wait_until(lambda: evaluate('document.documentElement.dataset.taigaFixture === "loaded"'), timeout=8)
        except TimeoutError as error:
            raise AssertionError('The registered content script did not run in the new Agent profile') from error
        result = {'build': int(browser['build']), 'profile': 'agent', 'contentScriptRan': True}
        if restart:
            restart()
            assert any(row['id'] == tab and row['active'] and row['url'] == address + '?fresh=1'
                       for row in command('tabs', {}))
            assert any(row['id'] == extension and row['enabled']
                       for row in command('extensions', {})['extensions'])
            command('navigate', {'tab': tab, 'url': address + '?fresh=2'})
            wait_until(lambda: evaluate('location.search === "?fresh=2" && '
                                        'document.documentElement.dataset.taigaFixture === "loaded"'))
            result['persistedAfterRestart'] = True
        return result
    finally:
        if sys.exception() is None:
            command('close', {'tab': tab})
        else:
            # A failed restart may already have stopped this disposable owner.
            # Cleanup must retain the original native shutdown failure.
            try:
                command('close', {'tab': tab})
            except (OSError, RuntimeError):
                pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--restart', action='store_true', help='verify the extension survives a full restart')
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-extension-fixture-') as directory, \
            ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        package = Path(directory)
        (package / 'manifest.json').write_text(json.dumps({
            'manifest_version': 3, 'name': 'TAIGA Profile Fixture', 'version': '1.0',
            'content_scripts': [{'matches': ['http://127.0.0.1/*'], 'js': ['fixture.js']}],
        }))
        (package / 'fixture.js').write_text('document.documentElement.dataset.taigaFixture = "loaded";\n')
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app) as (command, restart):
                print(json.dumps(check(command, package, f'http://127.0.0.1:{server.server_port}/',
                                       restart if args.restart else None)))
        finally:
            server.shutdown()


if __name__ == '__main__':
    main()
