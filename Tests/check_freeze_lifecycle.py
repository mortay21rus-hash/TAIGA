"""Native lifecycle freezing keeps page state and permits nondestructive handlers."""
import argparse
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Lock, Thread
import time
from urllib.parse import parse_qs, urlsplit

from check_frame_memory import trim_when_ready
from check_translation_switch import until
from check_webrtc import native_test_profile

CASES = {'none': 'frozen', 'pageshow': 'frozen', 'pagehide': 'frozen', 'unload': 'frozen',
         'beforeunload': 'protected', 'dirty': 'protected', 'active-audio': 'protected'}


class Fixture(BaseHTTPRequestHandler):
    ticks = Counter()
    lock = Lock()

    def log_message(self, *_):
        pass

    @classmethod
    def count(cls, case):
        with cls.lock:
            return cls.ticks[case]

    def do_GET(self):
        parsed = urlsplit(self.path)
        case = parsed.path.strip('/')
        if case == 'tick':
            name = parse_qs(parsed.query)['case'][0]
            with self.lock:
                self.ticks[name] += 1
            self.send_response(204)
            self.end_headers()
            return
        if case not in CASES:
            self.send_error(404)
            return
        script = '''window.qaToken=crypto.randomUUID();window.qaEvents={freeze:0,resume:0,pagehide:0,unload:0};
            document.addEventListener('freeze',()=>qaEvents.freeze++);
            document.addEventListener('resume',()=>qaEvents.resume++);
            history.replaceState({owned:'preserved'},'');
        '''
        if case in ['pageshow', 'pagehide', 'unload', 'beforeunload']:
            script += 'addEventListener(' + json.dumps(case) + ',()=>qaEvents[' + json.dumps(case) + ']++);'
        script += 'setInterval(()=>fetch("/tick?case=' + case + '",{cache:"no-store"}),200);'
        body = ('<!doctype html><meta charset=utf-8><title>Owned freeze lifecycle</title>'
                '<style>body{min-height:5000px}</style><audio preload=none src="/never-loaded.wav"></audio>'
                '<input id=field><script>' + script + '</script>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Permissions-Policy', 'unload=(self)')
        self.end_headers()
        self.wfile.write(body)


def exercise(c, base):
    c('settings', {'autoTranslate': False, 'sleepMinutes': 0})
    initial = c('tabs', {})
    control = next(t['id'] for t in initial if t['active'])
    report = {'build': int(c('status', {})['build']), 'cases': [], 'complete': False,
              'onlyOwnedSyntheticPages': True, 'devicePermissionsUsed': False}
    for case, expected in CASES.items():
        tab = c('open', {'url': base + '/' + case})['id']

        def ev(expression, gesture=False):
            result = c('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
                'expression': expression, 'returnByValue': True, 'userGesture': gesture}})
            assert 'exceptionDetails' not in result, str(result)[:300]
            return result['result'].get('value')

        until(lambda: ev('document.readyState==="complete"&&!!window.qaToken&&document.querySelector("audio").networkState===1'),
              'Owned dormant audio did not defer loading')
        token = ev('qaToken')
        assert ev('scrollTo(0,1337);scrollY') == 1337
        if case == 'dirty':
            ev('document.querySelector("input").focus()')
            c('cdp', {'tab': tab, 'method': 'Input.insertText', 'params': {'text': 'owned-unsaved-draft'}})
            ev('scrollTo(0,1337);true')
        elif case == 'active-audio':
            ev('''window.qaAudio=new AudioContext();const gain=qaAudio.createGain();gain.gain.value=0;
                const tone=qaAudio.createOscillator();tone.connect(gain);gain.connect(qaAudio.destination);tone.start();true''', True)
            until(lambda: ev('qaAudio.state') == 'running', 'Owned silent audio did not start')
        until(lambda: Fixture.count(case) > 0, 'Owned page timer did not begin', timeout=8)
        c('activate', {'tab': control})
        action = trim_when_ready(c, tab)['action']
        row = next(t for t in c('tabs', {}) if t['id'] == tab)
        time.sleep(.3)  # Allow a fetch already dispatched before freezing to arrive.
        start = Fixture.count(case)
        time.sleep(1.4)
        end = Fixture.count(case)
        c('activate', {'tab': tab})
        until(lambda: Fixture.count(case) > end, 'Owned page timer did not resume', timeout=8)
        state = ev('''({token:qaToken,state:history.state,scroll:scrollY,events:qaEvents,
            value:document.querySelector('input').value,paused:document.querySelector('audio').paused,
            mediaTime:document.querySelector('audio').currentTime})''')
        result = {'case': case, 'expected': expected, 'action': action, 'wasFrozen': row['frozen'],
            'sameDocument': state['token'] == token, 'historyPreserved': state['state'] == {'owned': 'preserved'},
            'scrollPreserved': state['scroll'] == 1337, 'timerRequestsWhileFrozen': end - start,
            'timerResumed': True, 'pagehideEvents': state['events']['pagehide'], 'unloadEvents': state['events']['unload'],
            'mediaUntouched': state['paused'] and state['mediaTime'] == 0,
            'draftPreserved': state['value'] == ('owned-unsaved-draft' if case == 'dirty' else '')}
        result['passed'] = (action == expected and result['sameDocument'] and result['historyPreserved']
            and result['scrollPreserved'] and result['mediaUntouched'] and result['draftPreserved']
            and result['pagehideEvents'] == 0 and result['unloadEvents'] == 0
            and (expected != 'frozen' or (row['frozen'] and end == start)))
        report['cases'].append(result)
        print(json.dumps(result), flush=True)
        c('close', {'tab': tab})
        until(lambda: all(t['id'] != tab for t in c('tabs', {})), 'Owned page did not close')
    report['exactInitialSession'] = c('tabs', {}) == initial
    geometry = c('geometry', {})
    report['keychainUIBlocked'] = geometry['keychainUIBlocked']
    report['modalFree'] = not geometry['sheet'] and not geometry['modalWindow']
    report['complete'] = True
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app) as (c, _):
                report = exercise(c, f'http://127.0.0.1:{server.server_port}')
        finally:
            server.shutdown()
    report['cleanNativeExit'] = True
    args.report.write_text(json.dumps(report, indent=2) + '\n')
    assert report['exactInitialSession'] and report['keychainUIBlocked'] and report['modalFree']
    assert all(case['passed'] for case in report['cases']), 'Native freeze lifecycle contract failed'


if __name__ == '__main__':
    main()
