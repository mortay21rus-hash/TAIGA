"""Test two-way WebRTC audio with a separate, isolated Playwright browser."""
import argparse
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import select
import subprocess
from threading import Thread
from urllib.parse import urlsplit

from check_media_playback import wait_until
from check_webrtc import native_command


FIXTURE = (Path(__file__).parent / 'fixtures/webrtc-peer.html').read_bytes()
BROWSER_DRIVER = """
const readline = require('node:readline');
const browserType = require(process.argv[1])[process.argv[2]];
const emit = value => console.log(JSON.stringify(value));
(async () => {
  const browser = await browserType.launch();
  try {
    const page = await browser.newPage();
    await page.goto(process.argv[3]);
    await page.getByRole('button', {name: 'Start synthetic audio'}).click();
    emit({version: browser.version()});
    for await (const line of readline.createInterface({input: process.stdin})) {
      const [method, argument] = JSON.parse(line);
      try {
        emit({value: await page.evaluate(([method, argument]) =>
          window.taigaPeer[method](argument), [method, argument])});
      } catch (error) { emit({error: error.message}); }
    }
  } finally { await browser.close(); }
})().catch(error => { console.error(error.message); process.exitCode = 1; });
"""


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if urlsplit(self.path).path != '/':
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(FIXTURE)))
        self.end_headers()
        self.wfile.write(FIXTURE)

    def log_message(self, *_args):
        pass


@contextmanager
def browser_peer(playwright, browser_type, url):
    with subprocess.Popen(['node', '-e', BROWSER_DRIVER, str(playwright), browser_type, url], text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
        def read():
            if not select.select([process.stdout], [], [], 20)[0]:
                raise TimeoutError('The isolated browser peer stopped answering')
            line = process.stdout.readline()
            if not line:
                raise RuntimeError('The isolated browser peer exited')
            reply = json.loads(line)
            if 'error' in reply:
                raise RuntimeError(reply['error'])
            return reply

        def request(method, argument=None):
            process.stdin.write(json.dumps([method, argument]) + '\n')
            process.stdin.flush()
            return read()['value']

        try:
            yield request, read()['version']
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=8)
            except subprocess.TimeoutExpired:
                process.terminate()
                process.wait(timeout=8)


def exercise(command, playwright, browser_type, url, turn_port):
    baseline = command('tabs', {})
    original = next(row['id'] for row in baseline if row['active'])
    relay_query = f'turn={turn_port}' if turn_port else ''
    caller_url = f'{url}?caller' + (f'&{relay_query}' if relay_query else '')
    receiver_url = f'{url}?{relay_query}' if relay_query else url
    tab = command('open', {'url': caller_url})['id']

    def evaluate(expression, gesture=False):
        response = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
            'expression': expression, 'awaitPromise': True, 'returnByValue': True,
            'userGesture': gesture,
        }})
        if 'exceptionDetails' in response:
            error = response['exceptionDetails'].get('exception', {})
            raise RuntimeError(error.get('description', 'The TAIGA peer did not respond'))
        return response['result'].get('value')

    def caller_status():
        return evaluate('taigaPeer.status()')

    def enough_audio(state):
        return (state['connection'] == 'connected' and state['packets'] > 5
                and state['samples'] > 0 and state['rms'] > 0.01)

    try:
        wait_until(lambda: evaluate('Boolean(window.taigaPeer)'))
        with browser_peer(playwright, browser_type, receiver_url) as (remote, version):
            assert evaluate('taigaPeer.start()', gesture=True)
            offer = evaluate('taigaPeer.offer()')
            answer = remote('answer', offer)
            assert evaluate('taigaPeer.accept(' + json.dumps(answer) + ')')

            def status_after_signaling():
                local = evaluate('taigaPeer.takeCandidates()')
                if local:
                    assert remote('addCandidates', local)
                received = remote('takeCandidates')
                if received:
                    assert evaluate('taigaPeer.addCandidates(' + json.dumps(received) + ')')
                return caller_status(), remote('status')

            try:
                wait_until(status_after_signaling, lambda rows: all(enough_audio(row) for row in rows), timeout=20)
                wait_until(lambda: caller_status().get('channel') == 'open')
                assert evaluate('taigaPeer.ping()')
                wait_until(lambda: caller_status()['echo'])
            except TimeoutError as error:
                raise AssertionError({'taiga': caller_status(), 'peer': remote('status')}) from error

            command('activate', {'tab': original})
            trim = command('memory', {'operation': 'trim', 'tab': tab})
            assert trim['results'] == [{'id': tab, 'action': 'protected'}], trim
            before, remote_before = caller_status(), remote('status')
            def advances(row, checkpoint):
                return (enough_audio(row) and row['packets'] > checkpoint['packets']
                        and row['samples'] > checkpoint['samples'])

            after = wait_until(caller_status, lambda row: advances(row, before))
            remote_after = wait_until(lambda: remote('status'), lambda row: advances(row, remote_before))
            assert evaluate('taigaPeer.ping()')
            wait_until(lambda: caller_status()['echo'])
            assert next(row for row in command('tabs', {}) if row['id'] == tab)['active'] is False
            candidate_type = 'relay' if turn_port else 'host'
            for state in (after, remote_after):
                assert state['codec'].lower() == 'audio/opus' and not state['errors'], state
                assert state['route'] == {'local': candidate_type, 'remote': candidate_type, 'protocol': 'udp'}, state
            target = command('cdp', {'tab': tab, 'method': 'Target.getTargetInfo', 'params': {}})['targetInfo']['targetId']
            assert evaluate('window.__taigaPeerReleaseProbe = true') is True
            assert evaluate('taigaPeer.stop()') and remote('stop')

        def release():
            result = command('memory', {'operation': 'trim', 'tab': tab})['results']
            if len(result) == 1 and result[0]['id'] == tab:
                action = result[0]['action']
                if action in ('suspension_requested', 'discarded'):
                    return action
            return None

        release_action = wait_until(release)
        if release_action == 'discarded':
            row = next(row for row in command('tabs', {}) if row['id'] == tab)
            assert row['live'] and row['discarded'] and not row['frozen'], row
        else:
            wait_until(lambda: not next(row for row in command('tabs', {}) if row['id'] == tab)['live'])
        command('activate', {'tab': tab})
        wait_until(lambda: evaluate('document.readyState === "complete" && Boolean(window.taigaPeer)'))
        # A reported memory action alone is insufficient: the old JavaScript
        # document must be gone. Retained discard also preserves the native
        # target and reports the browser's real discard flag after waking.
        assert evaluate('window.__taigaPeerReleaseProbe === undefined') is True
        was_discarded = evaluate('document.wasDiscarded')
        current_target = command('cdp', {'tab': tab, 'method': 'Target.getTargetInfo', 'params': {}})['targetInfo']['targetId']
        if release_action == 'discarded':
            assert was_discarded and current_target == target
        else:
            assert not was_discarded and current_target != target
        assert evaluate('taigaPeer.stop()')
        return {'build': int(command('status', {})['build']), 'peerEngine': browser_type, 'peerVersion': version,
                'independentBrowserProcesses': True, 'syntheticAudioOnly': True,
                'route': 'local-turn-only' if turn_port else 'direct-host-udp', 'candidatesUnmodified': True,
                'trickleICE': True,
                'taiga': after, 'peer': remote_after, 'bidirectionalOpus': True,
                'dataEcho': True, 'backgroundCallProtected': True,
                'documentReleasedAfterHangup': True, 'releaseAction': release_action,
                'oldDocumentDestroyed': True, 'nativeTargetRetained': current_target == target,
                'documentWasDiscarded': was_discarded,
                'decodedSamplesDuringBackgroundTrim': {'taiga': after['samples'] - before['samples'],
                                                       'peer': remote_after['samples'] - remote_before['samples']}}
    finally:
        command('close', {'tab': tab})
        wait_until(lambda: command('tabs', {}) == baseline)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--playwright', type=Path, required=True, help='installed Node Playwright package directory')
    parser.add_argument('--peer', choices=['webkit', 'chromium'], default='chromium')
    parser.add_argument('--turn-port', type=int, help='optional local UDP TURN port using the fixture credentials')
    args = parser.parse_args()
    if args.turn_port is not None and not 1024 <= args.turn_port <= 65535:
        parser.error('--turn-port must be an unprivileged UDP port')
    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with native_command(args.app) as command:
                result = exercise(command, args.playwright.resolve(), args.peer, f'http://127.0.0.1:{server.server_port}/',
                                  args.turn_port)
        finally:
            server.shutdown()
            thread.join()
    print(json.dumps({**result, 'ownedFixtureServerStopped': not thread.is_alive()}))


if __name__ == '__main__':
    main()
