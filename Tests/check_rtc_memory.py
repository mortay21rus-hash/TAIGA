"""Verify native memory trimming protects real data-only WebRTC connections in Development."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--report', type=Path)
args = parser.parse_args()
source = Path(__file__).resolve().parents[1]
expected = (Path.home() / 'Library/Application Support/TAIGA Development/control.json').resolve()
if Path(os.environ.get('TAIGA_CONTROL_FILE', str(expected))).resolve() != expected:
    raise SystemExit('Run only against the isolated TAIGA Development control file')
os.environ['TAIGA_CONTROL_FILE'] = str(expected)
spec = importlib.util.spec_from_file_location('taiga_mcp', source / 'Scripts/taiga_mcp.py')
client = importlib.util.module_from_spec(spec)
spec.loader.exec_module(client)
c = client.command
assert c('status', {})['profile'] == 'agent', 'Use the isolated agent profile'
baseline = {action: c(action, {}) for action in ['tabs', 'settings', 'extensions', 'miniapps']}
original = next(t['id'] for t in baseline['tabs'] if t['active'])
body = (source / 'Tests/fixtures/webrtc-loopback.html').read_bytes()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
owned = []
report = {'personalBrowserTouched': False, 'hostCandidatesRewrittenToLoopback': True,
          'nativeBuild': c('status', {}).get('build'), 'cases': {}}


def ev(tab, expression):
    return c('evaluate', {'tab': tab, 'expression': expression})


def dp(tab, method, params=None):
    return c('cdp', {'tab': tab, 'method': method, 'params': params or {}})


def wait(test):
    for _ in range(100):
        if test():
            return
        time.sleep(.05)
    raise TimeoutError('Owned RTC memory state did not settle')


def row(tab):
    return next(t for t in c('tabs', {}) if t['id'] == tab)


def fixture():
    tab = c('open', {'url': f'http://127.0.0.1:{server.server_port}/'})['id']
    owned.append(tab)
    wait(lambda: ev(tab, 'document.readyState === "complete" && !!window.taigaLoopback'))
    ev(tab, 'document.querySelectorAll("video,canvas").forEach(e=>e.remove());window.ownedMarker=crypto.randomUUID();true')
    return tab


def trim(tab, control):
    c('activate', {'tab': control})
    result = c('memory', {'operation': 'trim', 'tab': tab})
    assert next(t['id'] for t in c('tabs', {}) if t['active']) == control
    return next(t['action'] for t in result['results'] if t['id'] == tab)


def connect(tab):
    result = dp(tab, 'Runtime.evaluate', {'expression': 'taigaLoopback.start("data","loopback")',
                                         'awaitPromise': True, 'returnByValue': True, 'userGesture': True})
    assert 'exceptionDetails' not in result, result
    assert result['result']['value']['connected'] and result['result']['value']['echo']


try:
    control = c('open', {'url': 'data:text/html,<title>TAIGA owned RTC memory control</title>'})['id']
    owned.append(control)
    tab = fixture()
    connect(tab)
    marker = ev(tab, 'ownedMarker')
    target = dp(tab, 'Target.getTargetInfo')['targetInfo']['targetId']
    action = trim(tab, control)
    assert action == 'protected' and row(tab)['live'], 'Open data connection was discarded'
    assert ev(tab, 'ownedMarker') == marker and ev(tab, 'taigaLoopback.ping()')
    assert dp(tab, 'Target.getTargetInfo')['targetInfo']['targetId'] == target
    report['cases']['liveDataPeerSurvivesTrimWithEchoAndSameDocument'] = True

    descriptor = 'Object.getOwnPropertyDescriptor(RTCPeerConnection.prototype,"connectionState")'
    ev(tab, 'window.savedRTCGetter=' + descriptor + ';Object.defineProperty(RTCPeerConnection.prototype,"connectionState",{configurable:true,get(){return "closed"}});true')
    try:
        assert trim(tab, control) == 'protected' and row(tab)['live'] and ev(tab, 'taigaLoopback.ping()')
        report['cases']['modifiedGetterFailsClosed'] = True
    finally:
        ev(tab, 'Object.defineProperty(RTCPeerConnection.prototype,"connectionState",savedRTCGetter);delete window.savedRTCGetter;true')

    assert ev(tab, 'window.retainedClosedPeers=taigaLoopback.peers;taigaLoopback.stop()')['closed']
    assert ev(tab, 'retainedClosedPeers.length === 2 && retainedClosedPeers.every(p=>p.connectionState === "closed")')
    assert trim(tab, control) == 'suspension_requested'
    wait(lambda: not row(tab)['live'])
    report['cases']['closedRetainedPeersAllowOrdinaryUnload'] = True

    tab = fixture()
    ev(tab, 'window.savedRTCConstructor=RTCPeerConnection;window.RTCPeerConnection=function(){return Reflect.construct(savedRTCConstructor,arguments)};true')
    try:
        assert trim(tab, control) == 'protected' and row(tab)['live']
        report['cases']['modifiedConstructorFailsClosed'] = True
    finally:
        ev(tab, 'window.RTCPeerConnection=savedRTCConstructor;delete window.savedRTCConstructor;true')
    assert trim(tab, control) == 'suspension_requested'
    wait(lambda: not row(tab)['live'])
    report['cases']['ordinaryNoPeerPageStillUnloadsAfterProbeFailure'] = True
finally:
    try:
        for tab in owned:
            try:
                if row(tab)['live']:
                    ev(tab, 'window.taigaLoopback?.stop()')
            finally:
                c('close', {'tab': tab})
        wait(lambda: all(t['id'] not in owned for t in c('tabs', {})))
        c('activate', {'tab': original})
        after = c('tabs', {})
        identity = lambda rows: [(t['id'], t['url'], t['pinned']) for t in rows]
        report['originalTabsOrderPinsRestored'] = identity(after) == identity(baseline['tabs'])
        report['selectionRestored'] = next(t['id'] for t in after if t['active']) == original
        for action in ['settings', 'extensions', 'miniapps']:
            report[action + 'Preserved'] = c(action, {}) == baseline[action]
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)
        report['fixtureServerStopped'] = not thread.is_alive()
        if args.report:
            args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
            args.report.chmod(0o600)
        print(json.dumps(report, ensure_ascii=False, indent=2))
assert all(report[k] for k in ['originalTabsOrderPinsRestored', 'selectionRestored', 'settingsPreserved',
                              'extensionsPreserved', 'miniappsPreserved', 'fixtureServerStopped'])
