"""Verify download recovery by crashing a signed, isolated TAIGA Development."""
import argparse
from hashlib import sha256, shake_256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
from tempfile import mkdtemp
from threading import Event, Lock, Thread
from time import monotonic, sleep
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from taiga_update import write_json
from update_platform import executable_owners, inspect_app, running_owner

CASES = ('active', 'paused', 'unvalidated', 'post')
BLOCK_SIZE = 65536
LENGTH = 8 * 1024 * 1024
STOP_AFTER = 3 * 1024 * 1024
PAYLOAD = shake_256(b'taiga-download-crash-fixture').digest(LENGTH)
DIGEST = sha256(PAYLOAD).hexdigest()
ETAG = '"taiga-download-fixture"'


def until(operation, accept=bool, timeout=20):
    deadline = monotonic() + timeout
    while monotonic() < deadline:
        value = operation()
        if accept(value):
            return value
        sleep(0.1)
    raise TimeoutError('Expected browser state did not appear')


def filename(case):
    return case + '.bin'


def check(app, work):
    profile = work / 'profile'
    files = work / 'files'
    profile.mkdir(mode=0o700)
    files.mkdir(mode=0o700)
    release = Event()
    request_lock = Lock()
    requests = []
    results = {'build': app.build, 'cases': {}}

    class Fixture(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def log_message(self, *_):
            pass

        def handle(self):
            try:
                super().handle()
            except (BrokenPipeError, ConnectionResetError):
                pass

        def do_POST(self):
            self.rfile.read(int(self.headers.get('Content-Length', 0)))
            self.do_GET()

        def do_GET(self):
            path = urlsplit(self.path).path
            if path == '/':
                body = b'<title>TAIGA download recovery</title>'
                self.send_response(200)
                self.send_header('Content-Type', 'text/html; charset=utf-8')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            case = path.removeprefix('/').removesuffix('.bin')
            if case not in CASES or path != '/' + filename(case):
                self.send_error(404)
                return

            match = re.fullmatch(r'bytes=(\d+)-', self.headers.get('Range', ''))
            offset = int(match[1]) if match else 0
            if offset >= LENGTH:
                self.send_error(416)
                return
            with request_lock:
                requests.append({'case': case, 'method': self.command, 'offset': offset,
                                 'ifRange': self.headers.get('If-Range')})
            self.send_response(206 if match else 200)
            self.send_header('Content-Type', 'application/octet-stream')
            self.send_header('Content-Disposition', f'attachment; filename="{filename(case)}"')
            self.send_header('Content-Length', str(LENGTH - offset))
            self.send_header('Accept-Ranges', 'bytes')
            if case != 'unvalidated':
                self.send_header('ETag', ETAG)
            if match:
                self.send_header('Content-Range', f'bytes {offset}-{LENGTH - 1}/{LENGTH}')
            self.end_headers()
            for position in range(offset, LENGTH, BLOCK_SIZE):
                self.wfile.write(PAYLOAD[position:position + BLOCK_SIZE])
                if position + BLOCK_SIZE == STOP_AFTER and not release.wait(90):
                    return
                sleep(0.035)

    def launch():
        assert not executable_owners(app), 'The specified bundle is already running'
        log = work / 'native.log'
        subprocess.run(['/usr/bin/open', '-gn', '--env', f'TAIGA_DATA_DIR={profile}',
                        '--env', f'TAIGA_DEFAULTS_SUITE=app.taiga.qa.{work.name}',
                        '--stdout', str(log), '--stderr', str(log), '-a', str(app.path)],
                       check=True, timeout=30)

        def identify():
            try:
                return running_owner(app, profile)
            except (RuntimeError, FileNotFoundError):
                return None

        return until(identify)

    def item(control, case):
        matches = [row for row in control('downloads', {}) if row['name'] == filename(case)]
        assert len(matches) <= 1
        return matches[0] if matches else {}

    def saved(row):
        path = profile / 'downloads-personal.json'
        if not path.is_file():
            return False
        return any(entry['id'] == row['id'] and entry.get('nativeStart') == row['nativeStart']
                   and entry['path'] == row['path'] and entry['paused'] == row['paused']
                   for entry in json.loads(path.read_text()))

    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    home = f'http://127.0.0.1:{server.server_port}/'
    owner = None
    try:
        owner = launch()
        assert owner.status()['profile'] == 'personal'
        control = owner.control.command
        tab = control('open', {'url': home})['id']

        def evaluate(expression):
            return control('evaluate', {'tab': tab, 'expression': expression})

        until(lambda: evaluate('document.title') == 'TAIGA download recovery')
        context = control('cdp', {'tab': tab, 'method': 'Target.getTargetInfo'})
        control('cdp', {'tab': tab, 'method': 'Browser.setDownloadBehavior',
                        'params': {'behavior': 'allow', 'downloadPath': str(files),
                                   'browserContextId': context['targetInfo']['browserContextId']}})
        before = {}
        for case in CASES:
            url = json.dumps(home + filename(case))
            if case == 'post':
                action = f'''const form = Object.assign(document.createElement('form'),
                    {{method: 'POST', action: {url}}});
                    document.body.append(form); form.submit();'''
            else:
                action = f'Object.assign(document.createElement("a"), {{href: {url}, download: ""}}).click();'
            assert evaluate(f'(() => {{ {action} return true; }})()') is True
            row = until(lambda: item(control, case), lambda value: value.get('percent', 0) >= 10)
            assert row['nativeStart'] and not row['complete']
            if case == 'paused':
                assert control('downloads', {'id': row['id'], 'operation': 'pause'})['requested'] == 'pause'
                row = until(lambda: item(control, case), lambda value: value.get('paused'))
            until(lambda: saved(row))
            partial = Path(row['path'])
            assert partial.parent == files and partial.suffix == '.crdownload' and partial.is_file()
            before[case] = row
            results['cases'][case] = {'bytesBeforeCrash': partial.stat().st_size}

        # The signed development bundle owns the control file in this fresh
        # fixture directory. Verify its exact process identity before killing it.
        owner.check()
        os.kill(owner.pid, signal.SIGKILL)
        owner = None
        until(lambda: not executable_owners(app))
        with request_lock:
            assert sorted(request['case'] for request in requests) == sorted(CASES)
            assert any(request['case'] == 'post' and request['method'] == 'POST'
                       for request in requests)

        owner = launch()
        control = owner.control.command
        for case in ('active', 'paused'):
            recovered = until(lambda: item(control, case), lambda value: value.get('resumable'))
            previous = before[case]
            assert all(recovered[key] == previous[key] for key in ('id', 'nativeStart', 'path'))
            assert Path(recovered['path']).is_file()
            assert recovered.get('shutdownPaused')
            results['cases'][case]['recoveredAtStartup'] = True
        for case in ('unvalidated', 'post'):
            row = item(control, case)
            assert row['id'] == before[case]['id'] and not row.get('resumable')
            assert row.get('interrupted')
            results['cases'][case]['recoveredAtStartup'] = False
        with request_lock:
            assert len(requests) == len(CASES), 'Restart initiated a transfer without user action'
        results['noAutomaticNetworkRequest'] = True

        assert control('downloads', {'id': before['paused']['id'], 'operation': 'cancel'})['requested'] == 'cancel'
        until(lambda: item(control, 'paused').get('cancelled'))
        until(lambda: not Path(before['paused']['path']).exists())
        results['cases']['paused']['cancelRemovedPartial'] = True

        release.set()
        assert control('downloads', {'id': before['active']['id'], 'operation': 'resume'})['requested'] == 'resume'
        finished = until(lambda: item(control, 'active'), lambda row: row.get('complete'))
        output = Path(finished['path'])
        assert finished['id'] == before['active']['id'] and output == files / filename('active')
        assert sha256(output.read_bytes()).hexdigest() == DIGEST
        assert not Path(before['active']['path']).exists()
        with request_lock:
            resumed, = requests[len(CASES):]
            assert resumed['case'] == 'active' and resumed['method'] == 'GET'
            assert resumed['offset'] > 0 and resumed['ifRange'] == ETAG
        results['cases']['active'].update(resumeOffset=resumed['offset'], exactSHA256=DIGEST)
    finally:
        release.set()
        server.shutdown()
        server.server_close()
        results['requests'] = requests
        write_json(work / 'proof.json', results)
        if owner:
            owner.check()
            assert owner.control.command('quit', {})['requested']
            until(lambda: not executable_owners(app), timeout=30)
    print(json.dumps(results, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True, help='Dedicated TAIGA Development build')
    parser.add_argument('--work-dir', type=Path, required=True, help='Parent of the fresh QA profile')
    args = parser.parse_args()
    app = inspect_app(args.app)
    if app.bundle != 'app.taiga.browser.dev' or not app.engine['features'].get('resumableShutdown'):
        parser.error('Expected a signed TAIGA Development build with resumable downloads')
    args.work_dir.mkdir(parents=True, exist_ok=True)
    work = Path(mkdtemp(prefix='download-crash-', dir=args.work_dir.resolve()))
    print(work, flush=True)
    check(app, work)


if __name__ == '__main__':
    main()
