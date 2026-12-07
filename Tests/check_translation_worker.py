"""Verify local fallback after an isolated native system translator stops."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import subprocess
from threading import Thread

from check_translation_switch import ENGLISH, until
from check_webrtc import native_command
from update_platform import executable_owners, inspect_app

COUNT = 24
HELPER = 'TAIGA Translation'


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = ('<!doctype html><html lang="en"><title>Local translation recovery</title>'
                + ''.join(f'<p>{ENGLISH} {index}</p>' for index in range(COUNT))).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def worker_pid(parent, helper):
    output = subprocess.check_output(['/bin/ps', '-ww', '-axo', 'pid=,ppid=,comm='], text=True)
    for line in output.splitlines():
        columns = line.split(maxsplit=2)
        if len(columns) == 3 and columns[1] == str(parent) and columns[2] == str(helper):
            return int(columns[0])
    return None


def check(app, command, url):
    owner, = executable_owners(app)
    helper = app.path / 'Contents' / 'Helpers' / HELPER
    command('window', {'focus': True})
    command('settings', {'autoTranslate': True})
    tab = command('open', {'url': url})['id']
    before = [(row['id'], row['url']) for row in command('tabs', {})]
    def stop_worker():
        if pid := worker_pid(owner, helper):
            try:
                os.kill(pid, signal.SIGKILL)
                return pid
            except ProcessLookupError:
                pass
        return None

    killed = until(stop_worker, 'Page translation did not run in an isolated worker', timeout=10)

    def status(operation='status'):
        return command('translate', {'tab': tab, 'operation': operation})

    def evaluate(expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def translated():
        assert worker_pid(owner, helper) in (None, killed), 'TAIGA restarted the failed system translator'
        return evaluate('Array.from(document.querySelectorAll("p"))'
                        '.filter(p => /[а-яё]/iu.test(p.textContent)).length')

    until(lambda: translated() == COUNT, 'Local fallback did not translate the page', timeout=80)
    original = ENGLISH + f' {COUNT}'
    assert evaluate(f'const p = document.createElement("p"); p.textContent = {json.dumps(original)}; document.body.append(p); true')
    until(lambda: translated() == COUNT + 1, 'The dynamic paragraph did not use the local fallback', timeout=30)
    status('original')
    assert evaluate('Array.from(document.querySelectorAll("p")).map(p=>p.textContent)') == [
        ENGLISH + f' {index}' for index in range(COUNT + 1)]
    assert [(row['id'], row['url']) for row in command('tabs', {})] == before
    assert owner in executable_owners(app)
    geometry = command('geometry', {})
    assert geometry['keychainUIBlocked'] and not geometry['modalWindow'] and not geometry['sheet']
    return {'build': app.build, 'workerKilled': True, 'sameBrowserPIDAndTabs': True,
            'failedSystemWorkerNotRestarted': True, 'translatedAutomatically': COUNT + 1,
            'exactOriginal': True, 'modalFree': True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    app = inspect_app(args.app)
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_command(app.path) as command:
                report = check(app, command, f'http://127.0.0.1:{server.server_port}/')
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report))


if __name__ == '__main__':
    main()
