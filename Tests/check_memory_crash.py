"""Verify that the native memory command survives abrupt exit in an isolated profile."""
import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
from threading import Thread
from time import monotonic

from check_retained_memory import Fixture
from check_translation_switch import until
from check_webrtc import native_test_profile
from update_platform import inspect_app, running_owner


def check(app, origin, retained):
    profiles = []
    with native_test_profile(app.path, prepare_profile=profiles.append) as (command, restart):
        profile, = profiles
        session = profile / 'session-agent.json'
        command('settings', {'autoTranslate': False})
        control = next(row['id'] for row in command('tabs', {}) if row['active'])
        first = origin + '/first'
        tab = command('open', {'url': first})['id']

        def evaluate(expression):
            return command('evaluate', {'tab': tab, 'expression': expression})

        def ready(url):
            until(lambda: evaluate(f'document.readyState === "complete" && location.href === {json.dumps(url)}'),
                  'Fixture page did not finish loading')

        def row():
            return next(item for item in command('tabs', {}) if item['id'] == tab)

        def trim():
            return command('memory', {'operation': 'trim', 'tab': tab})['results'][0]['action']

        def on_disk():
            if not session.exists():
                return None
            saved = json.loads(session.read_text())
            if saved.get('selected') == control:
                return next((item for item in saved['tabs'] if item['id'] == tab), None)
            return None

        ready(first)
        url = first
        if retained:
            url = origin + '/second'
            command('navigate', {'tab': tab, 'url': url})
            ready(url)
        command('activate', {'tab': control})
        until(lambda: (on_disk() or {}).get('url') == url, 'Initial session was not saved')
        assert (on_disk() or {}).get('scroll') is None
        position = 2710 if retained else 1930
        assert evaluate(f'scrollTo(0,{position}); scrollY') == position
        owner = running_owner(app, profile)

        started = monotonic()
        expected = 'discarded' if retained or app.engine['features'].get('allFrameMemoryInspection') else 'suspension_requested'
        action = trim()
        assert action == expected, (expected, action)
        acknowledged = monotonic()
        # Only the verified Development process for the disposable profile.
        owner.check()
        os.kill(owner.pid, signal.SIGKILL)
        kill_delay_ms = round((monotonic() - acknowledged) * 1000, 2)
        trim_ms = round((acknowledged - started) * 1000, 2)
        restart(after_crash=True)
        checkpoint = (on_disk() or {}).get('scroll')
        assert checkpoint == {'url': url, 'x': 0, 'y': position}, (expected, checkpoint)
        assert not row()['live'] and row()['url'] == url
        command('activate', {'tab': tab})
        ready(url)
        until(lambda: evaluate('scrollY') == position, 'Scroll did not return after forced exit')
        history = command('cdp', {'tab': tab, 'method': 'Page.getNavigationHistory'})
        expected_urls = [first, url] if retained else [first]
        assert [entry['url'] for entry in history['entries']] == expected_urls
        assert history['currentIndex'] == len(expected_urls) - 1

        command('activate', {'tab': control})
        until(lambda: (on_disk() or {}).get('scroll') is None and on_disk() is not None,
              'Consumed checkpoint was not cleared')
        saved = session.read_bytes()
        damaged = b'{"tabs":'
        session.write_bytes(damaged)
        try:
            assert trim() == 'protected'
            assert row()['live'] and not row()['discarded']
            assert session.read_bytes() == damaged
            assert evaluate('scrollY') == position
        finally:
            session.write_bytes(saved)
        return {'action': action, 'trimMs': trim_ms, 'killAfterAcknowledgmentMs': kill_delay_ms,
                'restoredScroll': position, 'restoredHistoryEntries': len(expected_urls),
                'damagedSessionPreservedAndRendererKept': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    app = inspect_app(args.app)
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            origin = f'http://127.0.0.1:{server.server_port}'
            proof = {'build': app.build, 'retained': check(app, origin, retained=True),
                     'singleEntry': check(app, origin, retained=False)}
        finally:
            server.shutdown()
    print(json.dumps(proof, indent=2))
