"""Read sleeping pages through the regular MCP adapter without activating them."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
from threading import Event, Thread
from time import sleep

from check_frame_memory import trim_when_ready
from check_retained_memory import Fixture
from check_webrtc import native_test_profile, wait_for
from update_platform import inspect_app


class DelayedFixture(Fixture):
    def do_GET(self):
        if self.path == self.server.delayed_path:
            self.server.wake_hits += 1
            self.server.wake_requested.set()
            self.server.release_wake.wait(5)
        try:
            super().do_GET()
        except (BrokenPipeError, ConnectionResetError):
            pass


def check(command, restart, server, control_file, single_entry_discard=False, all_frame_memory=False):
    origin = f'http://127.0.0.1:{server.server_port}'
    command('settings', {'autoTranslate': False})
    original = command('tabs', {})
    owned = []
    bridge = Path(__file__).resolve().parents[1] / 'Scripts' / 'taiga_mcp.py'
    environment = {**os.environ, 'TAIGA_CONTROL_FILE': str(control_file)}

    def mcp(tool, tab, **arguments):
        request = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {
            'name': 'taiga_' + tool, 'arguments': {'tab': tab, **arguments}
        }}
        reply = subprocess.run([sys.executable, str(bridge)], input=json.dumps(request) + '\n',
                               env=environment, capture_output=True, text=True, check=True, timeout=45)
        result = json.loads(reply.stdout)
        assert result['id'] == 1
        return result['result']

    def value(result):
        assert not result.get('isError'), result
        return json.loads(result['content'][0]['text'])

    def state(tab):
        return next(row for row in command('tabs', {}) if row['id'] == tab)

    def activate(tab):
        assert command('activate', {'tab': tab})['id'] == tab

    def open_page(path):
        tab = command('open', {'url': origin + path})['id']
        owned.append(tab)
        ready(tab, path)
        return tab

    def ready(tab, path):
        wait_for(lambda: not state(tab)['loading'] and command('evaluate', {'tab': tab, 'expression':
                 f'document.readyState==="complete" && location.pathname==={json.dumps(path)}'}))

    def trim(tab):
        result = trim_when_ready(command, tab)
        assert result['action'] != 'protected', result.get('reason', 'Unexpected memory protection')
        return result['action']

    try:
        driver = open_page('/driver')
        target = open_page('/earlier')
        command('navigate', {'tab': target, 'url': origin + '/current'})
        ready(target, '/current')
        activate(driver)
        assert trim(target) == 'discarded' and state(target)['discarded']
        server.delayed_path = '/current'
        with ThreadPoolExecutor(max_workers=2) as pool:
            reading = pool.submit(mcp, 'evaluate', target, expression='document.title', readOnly=True)
            try:
                assert server.wake_requested.wait(4), reading.result(timeout=2)
                tree = pool.submit(mcp, 'snapshot', target)
                sleep(.15)
                assert not tree.done()
            finally:
                server.release_wake.set()
            assert value(reading.result(timeout=10)) == 'TAIGA retained memory'
            snapshot = value(tree.result(timeout=10))
            assert any(node.get('name', {}).get('value') == 'Draft' for node in snapshot['nodes'])
        assert server.wake_hits == 1
        assert state(driver)['active'] and not state(target)['discarded']
        assert value(mcp('evaluate', target, expression='[document.wasDiscarded, document.hidden]')) == [True, True]
        assert trim(target) == 'discarded'
        png = mcp('screenshot', target)
        assert png['content'][0]['mimeType'] == 'image/png'
        assert png['content'][0]['data'].startswith('iVBOR')
        assert state(driver)['active'] and not state(target)['discarded']

        single = open_page('/single')
        activate(driver)
        assert trim(single) == ('discarded' if all_frame_memory else 'suspension_requested')
        wait_for(lambda: state(single)['discarded'] if all_frame_memory else not state(single)['live'])
        assert value(mcp('evaluate', single, expression='location.pathname')) == '/single'
        assert state(single)['live'] and state(driver)['active']

        frozen = open_page('/frozen')
        assert value(mcp('evaluate', frozen, expression='''
            history.replaceState({tag:"kept"},"");
            window.ownedFrozenMarker="same-document";
            const audio=document.createElement("audio");
            audio.preload="none"; audio.src="/owned-dormant.wav";
            document.body.append(audio); true
        '''))
        wait_for(lambda: command('evaluate', {'tab': frozen, 'expression':
                 'document.querySelector("audio").networkState === HTMLMediaElement.NETWORK_IDLE'}))
        activate(driver)
        assert trim(frozen) == 'frozen'
        assert value(mcp('evaluate', frozen, expression=
                         'new Promise(resolve=>setTimeout(()=>resolve(history.state.tag),20))')) == 'kept'
        assert not state(frozen)['frozen'] and state(driver)['active']
        assert value(mcp('evaluate', frozen, expression='window.ownedFrozenMarker')) == 'same-document'

        if single_entry_discard:
            stateful = open_page('/stateful')
            assert value(mcp('evaluate', stateful, expression='history.replaceState({tag:"stateful-background"},""); true'))
            activate(driver)
            action = trim(stateful)
            assert action == 'discarded', {'action': action, 'state': state(stateful)}
            assert value(mcp('evaluate', stateful, expression='history.state.tag', readOnly=True)) == 'stateful-background'
            assert state(driver)['active'] and not state(stateful)['discarded']
            assert value(mcp('evaluate', stateful, expression='document.wasDiscarded && document.hidden'))

        server.wake_requested.clear()
        server.release_wake.clear()
        assert trim(target) == 'discarded'
        with ThreadPoolExecutor(max_workers=1) as pool:
            replaced = pool.submit(mcp, 'evaluate', target, expression='window.wakeProbeRan=true')
            try:
                assert server.wake_requested.wait(4)
                command('navigate', {'tab': target, 'url': origin + '/replacement'})
            finally:
                server.release_wake.set()
            assert replaced.result(timeout=10).get('isError')
        ready(target, '/replacement')
        assert value(mcp('evaluate', target, expression='typeof window.wakeProbeRan')) == 'undefined'
        assert state(driver)['active']

        restart()
        assert not state(target)['live'] and state(driver)['active']
        assert value(mcp('evaluate', target, expression='location.pathname', readOnly=True)) == '/replacement'
        trail = command('cdp', {'tab': target, 'method': 'Page.getNavigationHistory'})
        assert len(trail['entries']) >= 2 and state(driver)['active']
    finally:
        server.release_wake.set()
        for tab in reversed(owned):
            command('close', {'tab': tab})
        wait_for(lambda: command('tabs', {}) == original)
    return {'build': command('status', {})['build'], 'mcpStdio': True,
            'retainedAndReleasedTabsWokeInBackground': not all_frame_memory,
            'retainedAndPlainTabsWokeInBackground': True,
            'frozenTabResumedWithoutReload': True,
            'singleEntryWokeInBackground': single_entry_discard,
            'readOnlyAndAccessibilitySharedOneLoad': True, 'backgroundScreenshot': True,
            'pendingReadRejectedOnNavigation': True, 'coldSessionTabWokeWithHistory': True,
            'originalSessionExact': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), DelayedFixture) as server:
        server.delayed_path = None
        server.wake_hits = 0
        server.wake_requested = Event()
        server.release_wake = Event()
        Thread(target=server.serve_forever, daemon=True).start()
        profile = []
        try:
            with native_test_profile(args.app, prepare_profile=profile.append) as (command, restart):
                proof = check(command, restart, server, profile[0] / 'control.json',
                              inspect_app(args.app).engine['features'].get('singleEntryRetainedDiscard', False),
                              inspect_app(args.app).engine['features'].get('allFrameMemoryInspection', False))
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof))
