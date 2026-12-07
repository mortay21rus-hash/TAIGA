"""Freeze live lifecycle/dynamic documents without losing their state or drafts."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
import time
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

from check_frame_memory import FrameFixture, trim_when_ready
from check_translation_switch import until
from check_webrtc import native_test_profile, wait_for


class Fixture(FrameFixture):
    def do_GET(self):
        if urlsplit(self.path).path != '/lifecycle':
            return super().do_GET()
        query = parse_qs(urlsplit(self.path).query)
        case, key = query['case'][0], query['heartbeat'][0]
        event = 'unload' if case == 'dirty-unload' else case
        script = '''window.ownedStamp=crypto.randomUUID();window.ownedUnloadEvents=0;
          window.ownedHandler=()=>ownedUnloadEvents++;
        '''
        if event != 'none':
            script += 'addEventListener(' + json.dumps(event) + ',ownedHandler);'
        script += 'setInterval(()=>fetch(' + json.dumps('/tick?heartbeat=' + key + '&side=root') + ',{cache:"no-store"}),100);'
        body = ('<!doctype html><meta charset=utf-8><title>Owned background lifecycle</title>'
                '<style>body{min-height:7000px}</style><input id="rootDraft">'
                '<script>' + script + '</script>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Permissions-Policy', 'unload=(self)')
        self.end_headers()
        self.wfile.write(body)


CASES = [
    ('none', None, 'discarded'),
    ('pagehide', None, 'frozen'),
    ('unload', None, 'frozen'),
    ('beforeunload', None, 'protected'),
    ('dirty-unload', None, 'protected'),
    ('dynamic-same', 'plain', 'frozen'),
    ('dynamic-cross', 'plain', 'frozen'),
    ('dynamic-closed-cross', 'plain', 'frozen'),
    ('dynamic-cross', 'controlled', 'protected'),
    ('dynamic-cross', 'rtc', 'protected'),
    ('dynamic-closed-cross', 'shadow-scripted', 'protected'),
    ('dynamic-cross', 'unload', 'protected'),
    ('oversize', 'plain', 'protected'),
]


def check(c, base, requested=None, report=None, restart=None):
    c('settings', {'autoTranslate': False, 'sleepMinutes': 0})
    initial = c('tabs', {})
    control = next(t['id'] for t in initial if t['active'])
    if report is None:
        report = {}
    report.update(build=int(c('status', {})['build']), complete=False,
                  onlyOwnedSyntheticPages=True, cases=[], fullSuite=requested is None)
    for kind, mode, expected in CASES:
        label = kind + ('/' + mode if mode else '')
        if requested and label not in requested:
            continue
        key = uuid4().hex
        path = '/parent?kind=' + kind + '&mode=' + mode if mode else '/lifecycle?case=' + kind
        tab = c('open', {'url': base + path + '&heartbeat=' + key})['id']

        def row():
            return next(t for t in c('tabs', {}) if t['id'] == tab)

        def ev(expression):
            return c('evaluate', {'tab': tab, 'expression': expression})

        def child(operation):
            return ev('askOwnedChild(' + json.dumps(operation) + ')')

        def root_state():
            return ev('''({stamp:ownedStamp,history:history.state,
              session:sessionStorage.getItem('owned-root'),scroll:scrollY,
              draft:document.querySelector('#rootDraft').value,
              unloadEvents:window.ownedUnloadEvents??0,discarded:document.wasDiscarded})''')

        try:
            wait_for(lambda: not row()['loading'] and ev('document.readyState==="complete" && !!window.ownedStamp'))
            if mode:
                wait_for(lambda: ev('typeof askOwnedChild==="function" && !!window.ownedChildWindow'))
                wait_for(lambda: child('state')['ready'] == 'complete')
            ev('history.replaceState({owned:"root"},"");sessionStorage.setItem("owned-root","retained");scrollTo(0,1337);true')
            if kind == 'dirty-unload':
                ev('rootDraft.focus();true')
                c('cdp', {'tab': tab, 'method': 'Input.insertText', 'params': {'text': 'owned root draft'}})
            if mode == 'controlled':
                child('focus')
                c('cdp', {'tab': tab, 'method': 'Input.insertText', 'params': {'text': 'owned child draft'}})
                child('blur')
            original_root = root_state()
            original_child = child('seed') if mode else None
            sides = ['root', 'child'] if mode else ['root']
            wait_for(lambda: all(Fixture.count_ticks(key, side) > 0 for side in sides))
            c('activate', {'tab': control})
            last = None

            def reached():
                nonlocal last
                last = trim_when_ready(c, tab)
                return last['action'] == expected

            try:
                until(reached, label + ': expected ' + expected, timeout=8)
            except AssertionError as error:
                report['cases'].append({'case': label, 'expected': expected, 'result': last, 'passed': False})
                raise AssertionError(label + ': expected ' + expected + ', got ' + repr(last)) from error
            sleeping = row()
            time.sleep(.3)
            before = {side: Fixture.count_ticks(key, side) for side in sides}
            time.sleep(1.2)
            after = {side: Fixture.count_ticks(key, side) for side in sides}
            if expected in ['frozen', 'discarded']:
                assert after == before, label + ': background timer continued'
            c('activate', {'tab': tab})
            wait_for(lambda: not row()['loading'] and ev('document.readyState==="complete" && !!window.ownedStamp'))
            wait_for(lambda: all(Fixture.count_ticks(key, side) > after[side] for side in sides))
            if expected == 'discarded':
                wait_for(lambda: root_state()['scroll'] == 1337)
            restored = root_state()
            if expected != 'discarded':
                assert restored == original_root, label + ': live root state changed'
                if mode:
                    assert child('state') == original_child, label + ': live child state changed'
            else:
                assert restored['discarded'] and restored['history'] == {'owned': 'root'}
                assert restored['session'] == 'retained' and restored['scroll'] == 1337
            result = {'case': label, 'expected': expected, 'action': last['action'],
                      'wasFrozen': sleeping['frozen'], 'wasDiscarded': sleeping['discarded'],
                      'statePreserved': True, 'timersStopped': after == before,
                      'sameLiveDocuments': expected != 'discarded',
                      'timerRequestsWhileSleeping': {side: after[side] - before[side] for side in sides},
                      'unloadEventsDispatched': restored['unloadEvents'],
                      'timersResumed': True, 'passed': True}
            report['cases'].append(result)
            print(json.dumps(result), flush=True)
        finally:
            if row()['live'] and not row()['discarded']:
                if mode:
                    child('cleanup')
                else:
                    ev("removeEventListener('beforeunload',window.ownedHandler);true")
            c('close', {'tab': tab})
            wait_for(lambda: all(t['id'] != tab for t in c('tabs', {})))
    if requested is None:
        tab = c('open', {'url': base + '/parent?kind=busy&mode=plain'})['id']
        try:
            wait_for(lambda: not next(t for t in c('tabs', {}) if t['id'] == tab)['loading'] and
                     c('evaluate', {'tab': tab, 'expression': 'document.readyState==="complete" && !!window.ownedChildWindow'}))
            stamp = c('evaluate', {'tab': tab, 'expression': 'ownedStamp'})
            # The inspector reads the real constructor after capturing its
            # frame lease. Mutate this owned document there, without an MCP
            # input updating lastUsed and masking native membership checks.
            c('evaluate', {'tab': tab, 'expression': '''(()=>{
              const original=RTCPeerConnection;window.ownedAddedDuringInspection=false;
              Object.defineProperty(window,'RTCPeerConnection',{configurable:true,get(){
                if(!ownedAddedDuringInspection){ownedAddedDuringInspection=true;
                  const frame=document.createElement('iframe');frame.srcdoc='<p>Owned late child</p>';document.body.append(frame);}
                return original;
              }});return true;
            })()'''})
            c('activate', {'tab': control})
            action = trim_when_ready(c, tab)['action']
            assert action in ['changed', 'protected'], 'A changed native frame set was suspended'
            current = next(t for t in c('tabs', {}) if t['id'] == tab)
            assert current['live'] and not current['frozen'] and not current['discarded']
            assert c('evaluate', {'tab': tab, 'expression': 'ownedAddedDuringInspection && ownedStamp===' + json.dumps(stamp)})
            report['frameAddedDuringInspectionProtected'] = True
        finally:
            c('close', {'tab': tab})
            wait_for(lambda: all(t['id'] != tab for t in c('tabs', {})))
        for path in ['/lifecycle?case=unload&heartbeat=' + uuid4().hex,
                     '/parent?kind=dynamic-cross&mode=plain']:
            tab = c('open', {'url': base + path})['id']
            wait_for(lambda: not next(t for t in c('tabs', {}) if t['id'] == tab)['loading'] and
                     c('evaluate', {'tab': tab, 'expression': 'document.readyState==="complete" && !!window.ownedStamp'}))
            c('activate', {'tab': control})
            until(lambda: c('memory', {'operation': 'trim', 'tab': tab})['results'][0]['action'] == 'frozen',
                  'Owned closing fixture did not freeze', timeout=10)
            c('close', {'tab': tab})
            wait_for(lambda: all(t['id'] != tab for t in c('tabs', {})))
        report['backgroundFrozenClosePassed'] = True
        assert restart is not None
        tab = c('open', {'url': base + '/parent?kind=dynamic-cross&mode=plain'})['id']
        wait_for(lambda: not next(t for t in c('tabs', {}) if t['id'] == tab)['loading'] and
                 c('evaluate', {'tab': tab, 'expression': 'document.readyState==="complete" && !!window.ownedStamp'}))
        c('evaluate', {'tab': tab, 'expression': 'sessionStorage.setItem("owned-cold-root","kept");true'})
        c('activate', {'tab': control})
        until(lambda: c('memory', {'operation': 'trim', 'tab': tab})['results'][0]['action'] == 'frozen',
              'Owned restart fixture did not freeze', timeout=10)
        restart()
        assert next(t['id'] for t in c('tabs', {}) if t['active']) == control
        c('activate', {'tab': tab})
        wait_for(lambda: c('evaluate', {'tab': tab, 'expression': 'document.readyState==="complete" && !!window.ownedStamp'}))
        assert c('evaluate', {'tab': tab, 'expression': 'sessionStorage.getItem("owned-cold-root")'}) == 'kept'
        c('close', {'tab': tab})
        wait_for(lambda: all(t['id'] != tab for t in c('tabs', {})))
        report['normalRestartWithFrozenDocumentPassed'] = True
    c('activate', {'tab': control})
    assert c('tabs', {}) == initial
    geometry = c('geometry', {})
    report.update(complete=True, originalSessionExact=True,
                  keychainUIBlocked=geometry['keychainUIBlocked'],
                  modalFree=not geometry['sheet'] and not geometry['modalWindow'],
                  personalProfileTouched=False, devicePermissionsUsed=False)
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--case', action='append', choices=[k + ('/' + m if m else '') for k, m, _ in CASES])
    args = parser.parse_args()
    proof = {'complete': False}
    try:
        with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                with native_test_profile(args.app) as (c, restart):
                    check(c, f'http://127.0.0.1:{server.server_port}', args.case, proof, restart)
            finally:
                server.shutdown()
        proof['cleanNativeExit'] = True
    finally:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
