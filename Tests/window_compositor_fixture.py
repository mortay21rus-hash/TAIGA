"""Owned native pages and bounded browser frame-counter observations."""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
import time

from check_translation_switch import until
from check_webrtc import native_test_profile


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if not self.path.startswith('/page/'):
            self.send_error(404)
            return
        body = b'''<!doctype html><meta charset=utf-8><title>Owned hidden frames</title>
        <style>html{background:#0b607b}body{margin:0;min-height:5000px;
        background:linear-gradient(#0b607b,#05a286);color:white;font:20px system-ui}
        textarea{margin:30px;width:300px;height:100px}</style>
        <textarea aria-label="Owned draft"></textarea><p>Owned native compositor fixture</p>
        <script>window.qaToken=crypto.randomUUID();window.qaEvents={pagehide:0,unload:0};
        history.replaceState({owned:'kept'},'');
        addEventListener('pagehide',()=>qaEvents.pagehide++);
        addEventListener('unload',()=>qaEvents.unload++);</script>'''
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Permissions-Policy', 'unload=(self)')
        self.end_headers()
        self.wfile.write(body)


def frame_counts(c, tab):
    def cdp(method, params=None):
        return c('cdp', {'tab': tab, 'method': method, 'params': params or {}})
    c('events', {'tab': tab, 'start': True, 'clear': True})
    cdp('Tracing.start', {'transferMode': 'ReturnAsStream', 'streamFormat': 'json',
        'traceConfig': {'recordMode': 'recordUntilFull', 'traceBufferSizeInKb': 8192,
            'includedCategories': ['disabled-by-default-memory-infra'], 'excludedCategories': ['*'],
            'enableSampling': False, 'enableSystrace': False, 'memoryDumpConfig': {'triggers': []}}})
    try:
        dump = cdp('Tracing.requestMemoryDump', {'deterministic': False, 'levelOfDetail': 'background'})
        assert dump['success'], 'Owned memory dump failed'
    finally:
        cdp('Tracing.end')
    events = []

    def completed():
        events.extend(c('events', {'tab': tab, 'clear': True}))
        return next((e['params'] for e in events if e['method'] == 'Tracing.tracingComplete'), None)

    until(completed, 'Owned memory trace did not complete')
    complete = next(e['params'] for e in events if e['method'] == 'Tracing.tracingComplete')
    assert not complete['dataLossOccurred'], 'Owned memory trace lost data'
    handle, data = complete['stream'], bytearray()
    try:
        for _ in range(256):
            part = cdp('IO.read', {'handle': handle, 'size': 65536})
            data.extend(base64.b64decode(part['data']) if part.get('base64Encoded') else part['data'].encode())
            assert len(data) < 8 * 1024 * 1024
            if part['eof']:
                break
        else:
            raise AssertionError('Owned memory stream did not terminate')
    finally:
        cdp('IO.close', {'handle': handle})
        c('events', {'tab': tab, 'stop': True, 'clear': True})
    counts = []
    for event in json.loads(data)['traceEvents']:
        dump = event.get('args', {}).get('dumps', {}).get('allocators', {}).get('frame_evictor')
        if dump:
            counts.append({name: int(value['value'], 16) for name, value in dump['attrs'].items()})
    assert len(counts) == 1, 'Expected one browser frame eviction manager'
    return counts[0]


def exercise(c, base):
    c('settings', {'autoTranslate': False, 'sleepMinutes': 0})
    c('window', {'width': 1360, 'height': 860, 'focus': True})
    blank = c('open', {'url': 'about:blank'})['id']
    time.sleep(3)
    for tab in c('tabs', {}):
        if tab['id'] != blank:
            c('close', {'tab': tab['id']})

    def cdp(tab, method, params=None):
        return c('cdp', {'tab': tab, 'method': method, 'params': params or {}})

    def ev(tab, expression):
        result = cdp(tab, 'Runtime.evaluate', {'expression': expression, 'returnByValue': True})
        assert 'exceptionDetails' not in result, str(result)[:200]
        return result['result'].get('value')

    def state(tab):
        value = ev(tab, '''({token:qaToken,scroll:scrollY,width:innerWidth,height:innerHeight,
            history:history.state,value:document.querySelector('textarea').value,
            events:qaEvents,visibility:document.visibilityState})''')
        value['loader'] = cdp(tab, 'Page.getFrameTree')['frameTree']['frame']['loaderId']
        return value

    owned, initial = [], {}
    for i in range(15):
        tab = c('open', {'url': base + '/page/' + str(i)})['id']
        owned.append(tab)
        until(lambda: ev(tab, 'document.readyState==="complete"&&!!window.qaToken'), 'Owned fixture did not load')
        if i == 0:
            ev(tab, 'document.querySelector("textarea").focus();true')
            cdp(tab, 'Input.insertText', {'text': 'owned-unsaved-draft'})
        assert ev(tab, 'scrollTo(0,1337);scrollY') == 1337
        initial[tab] = state(tab)
    c('close', {'tab': blank})
    # Lay out each real surface once after the final tab-row height is known.
    for tab in owned:
        c('activate', {'tab': tab})
        laid_out = state(tab)
        assert laid_out['token'] == initial[tab]['token'], 'Fixture reloaded while switching'
        initial[tab] = laid_out
    time.sleep(2)
    frames = frame_counts(c, owned[-1])
    hidden_states = {tab: state(tab) for tab in owned}
    checks = []
    for tab in owned:
        hidden = hidden_states[tab]
        c('activate', {'tab': tab})
        if ev(tab, 'document.visibilityState') != 'visible':
            c('window', {'focus': True})
        until(lambda: ev(tab, 'document.visibilityState==="visible"'), 'Selected fixture stayed hidden')
        after = state(tab)
        keys = ['token', 'scroll', 'width', 'height', 'history', 'value', 'events', 'loader']
        checks.append({'sameDocumentState': all(initial[tab][k] == after[k] == hidden[k] for k in keys),
                       'wasHidden': hidden['visibility'] == 'hidden',
                       'expectedHidden': tab != owned[-1]})
    geometry = c('geometry', {'diagnostics': True})
    report = {'build': int(c('status', {})['build']), 'frames': frames, 'documents': checks,
              'onlyOwnedPages': True, 'noSyntheticMemoryAllocations': True,
              'privacyGrantsUsed': False, 'window': geometry['window'],
              'visibleNativeSurfaces': len(geometry['surfaces']),
              'modalFree': not geometry['modalWindow'] and not geometry['sheet'],
              'keychainUIBlocked': geometry['keychainUIBlocked']}
    report['documentsPreserved'] = all(x['sameDocumentState'] for x in checks)
    report['visibilityPreserved'] = all(x['wasHidden'] == x['expectedHidden'] for x in checks)
    report['hiddenFramesReleased'] = frames['locked_frames'] == 1
    print(json.dumps({k: v for k, v in report.items() if k != 'documents'}), flush=True)
    return report
