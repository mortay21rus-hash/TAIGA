"""Native local WebRTC acceptance; synthetic tracks only, no device permissions or remote peers."""
import argparse
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import threading
import time
from uuid import uuid4

source = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(source / 'Scripts'))
from taiga_mcp import LocalControl
from update_platform import executable_owners, inspect_app, running_owner

body = (source / 'Tests/fixtures/webrtc-loopback.html').read_bytes()



def wait_for(read):
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        try:
            value = read()
            if value:
                return value
        except (OSError, RuntimeError):
            pass
        time.sleep(.1)
    raise TimeoutError('The isolated Development browser did not reach the expected state')


def assert_clean_native_exit(profile):
    log = profile / 'Chromium/engine.log'
    if log.exists() and b':FATAL:' in log.read_bytes():
        raise RuntimeError('The isolated browser logged a fatal error during its run or shutdown')


@contextmanager
def native_command(app_path, launch_args=()):
    if app_path is None:
        expected = (Path.home() / 'Library/Application Support/TAIGA Development/control.json').resolve()
        if Path(os.environ.get('TAIGA_CONTROL_FILE', str(expected))).resolve() != expected:
            raise RuntimeError('Run only against the isolated TAIGA Development control file')
        yield LocalControl(expected).command
        return

    with native_test_profile(app_path, launch_args) as (command, _restart):
        yield command


@contextmanager
def native_test_profile(app_path, launch_args=(), prepare_profile=None, defaults_suite=None, *, foreground=False, initial_frame=None):
    app = inspect_app(app_path)
    if app.bundle != 'app.taiga.browser.dev' or executable_owners(app):
        raise RuntimeError('Use a stopped signed TAIGA Development bundle')
    with TemporaryDirectory(prefix='taiga-webrtc-check-') as temporary:
        profile = Path(temporary).resolve()
        if prepare_profile:
            prepare_profile(profile)
        if defaults_suite is not None and not defaults_suite.startswith('app.taiga.qa.'):
            raise RuntimeError('Use a disposable QA defaults suite')
        suite = defaults_suite or 'app.taiga.qa.webrtc.' + uuid4().hex
        command = None
        def launch():
            nonlocal command
            flags = '-gjn' if initial_frame else ('-n' if foreground else '-gn')
            launch = ['open', flags, '--env', f'TAIGA_DATA_DIR={profile}',
                      '--env', f'TAIGA_DEFAULTS_SUITE={suite}', '-a', str(app.path)]
            if launch_args:
                launch.extend(['--args', *launch_args])
            subprocess.run(launch, check=True)
            command = wait_for(lambda: running_owner(app, profile)).control.command
            if initial_frame:
                command('window', initial_frame)
                command('window', {'focus': True})
            wait_for(lambda: command('extensions', {})['available'])

        def stop():
            nonlocal command
            if command:
                command('quit', {})
                wait_for(lambda: not executable_owners(app))
                command = None
                assert_clean_native_exit(profile)

        def call(action, arguments):
            if command is None:
                raise RuntimeError('The isolated browser is stopped')
            return command(action, arguments)

        def restart(*, after_crash=False, before_launch=None):
            nonlocal command
            if after_crash:
                wait_for(lambda: not executable_owners(app))
                command = None
            else:
                stop()
            if before_launch:
                before_launch()
            launch()
            assert command('status', {})['profile'] == 'agent'
            assert command('geometry', {})['keychainUIBlocked']

        try:
            launch()
            command('profile', {'profile': 'agent'})
            wait_for(lambda: command('status', {})['profile'] == 'agent'
                     and command('extensions', {})['available'])
            assert command('geometry', {})['keychainUIBlocked']
            yield call, restart
        finally:
            try:
                stop()
            finally:
                subprocess.run(['defaults', 'delete', suite], capture_output=True)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != '/':
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def mini_app_state(catalog):
    # Missing icons can finish loading during a fresh-profile check.
    apps = [{key: value for key, value in app.items() if key != 'hasFavicon'}
            for app in catalog['apps']]
    return {**catalog, 'apps': apps}


def exercise(c, route, report_path):
    assert c('status', {})['profile'] == 'agent', 'Use the isolated agent profile'
    baseline = {action: c(action, {}) for action in ['tabs', 'settings', 'extensions', 'miniapps']}
    original = next(tab['id'] for tab in baseline['tabs'] if tab['active'])
    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    owned = None
    report = {'scope': 'Local data channel and synthetic audio and video',
              'personalBrowserTouched': False, 'remotePeerOrSTUNUsed': False,
              'hostCandidatesRewrittenToLoopback': route == 'loopback',
              'nativeBuild': c('status', {}).get('build'), 'cases': {}}
    def evaluate(expression):
        return c('evaluate', {'tab': owned, 'expression': expression})

    try:
        owned = c('open', {'url': f'http://127.0.0.1:{server.server_port}/'})['id']
        for _ in range(100):
            if evaluate('document.readyState === "complete" && !!window.taigaLoopback'):
                break
            time.sleep(.05)
        else:
            raise TimeoutError('Owned WebRTC fixture did not load')
        for codec in ['data', 'VP8', 'H264']:
            if codec != 'data' and not evaluate('document.visibilityState === "visible"'):
                # An occluded window pauses requestAnimationFrame, which is
                # this fixture's video source, even with a healthy RTP path.
                # Wait for the real page to be visible; never rewrite browser
                # throttling policy or replace the media-decoding assertion.
                print('Activate TAIGA Development: the video canvas requires a visible page.',
                      file=sys.stderr, flush=True)
                wait_for(lambda: evaluate('document.visibilityState === "visible"'))
            result = c('cdp', {'tab': owned, 'method': 'Runtime.evaluate', 'params': {
                'expression': 'taigaLoopback.start(' + json.dumps(codec) + ',' + json.dumps(route) + ')',
                'awaitPromise': True, 'returnByValue': True, 'userGesture': True}})
            if 'exceptionDetails' in result:
                error = result['exceptionDetails'].get('exception', {}).get('description', 'WebRTC evaluation failed')
                report['cases'][codec] = {'failed': True, 'error': error}
                raise AssertionError(error)
            value = result['result']['value']
            report['cases'][codec] = value
            assert value['connected'] and value['echo'] and not value['errors'], codec
            if codec != 'data':
                assert value['audioState'] == 'running' and value['videoWidth'] == 320, codec
                assert value['received']['video'][0]['codec'].lower() == 'video/' + codec.lower(), codec
                assert value['received']['audio'][0]['codec'].lower() == 'audio/opus', codec
            stopped = evaluate('taigaLoopback.stop()')
            assert stopped['closed'], codec + ' did not close all tracks/peers'
            report['cases'][codec]['closedCleanly'] = True
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)
        if owned:
            try:
                evaluate('window.taigaLoopback?.stop()')
            finally:
                c('close', {'tab': owned})
                for _ in range(100):
                    if all(tab['id'] != owned for tab in c('tabs', {})):
                        break
                    time.sleep(.05)
        c('activate', {'tab': original})
        after = c('tabs', {})
        identity = lambda rows: [(t['id'], t['url'], t['pinned']) for t in rows]
        report['originalTabsOrderPinsRestored'] = identity(after) == identity(baseline['tabs'])
        report['selectionRestored'] = next(t['id'] for t in after if t['active']) == original
        for action in ['settings', 'extensions']:
            report[action + 'Preserved'] = c(action, {}) == baseline[action]
        mini_apps = c('miniapps', {})
        report['miniappsPreserved'] = mini_app_state(mini_apps) == mini_app_state(baseline['miniapps'])
        report['faviconStateChanged'] = report['miniappsPreserved'] and mini_apps != baseline['miniapps']
        report['fixtureServerStopped'] = not thread.is_alive()
        report['allRequestedCasesPassed'] = len(report['cases']) == 3 and all(
            case.get('closedCleanly', False) for case in report['cases'].values())
        if report_path:
            report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
            report_path.chmod(0o600)
        print(json.dumps(report, ensure_ascii=False, indent=2))
    assert all(report[k] for k in ['originalTabsOrderPinsRestored', 'selectionRestored',
                                  'settingsPreserved', 'extensionsPreserved', 'miniappsPreserved', 'fixtureServerStopped'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, help='launch a stopped signed Development bundle with a temporary profile')
    parser.add_argument('--report', type=Path)
    parser.add_argument('--route', choices=['default', 'loopback'], default='default',
                        help='loopback rewrites only this fixture host candidates to 127.0.0.1')
    args = parser.parse_args()
    with native_command(args.app) as command:
        exercise(command, args.route, args.report)


if __name__ == '__main__':
    main()
