"""Verify real memory release preserves state inside ordinary closed shadow hosts."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
import time

from check_webrtc import native_test_profile

SOURCE = Path(__file__).resolve().parents[1]
DRAFT = 'taiga-owned-unsaved-draft'
CASES = ['pristine', 'plain', 'open-div', 'closed-custom', 'closed-custom-pristine', 'closed-custom-live',
         'closed-div', 'closed-span',
         'plain-scripted', 'closed-div-scripted', 'closed-div-pristine',
         'closed-div-select', 'closed-div-checkbox', 'closed-div-editable', 'closed-div-media', 'closed-div-late']


def until(read, accept=bool, seconds=35):
    deadline = time.monotonic() + seconds
    last = None
    while time.monotonic() < deadline:
        last = read()
        if accept(last):
            return last
        time.sleep(.1)
    raise AssertionError('Owned shadow fixture did not settle: ' + str(last)[:300])


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == '/owned-events':
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            try:
                for _ in range(80):
                    self.wfile.write(b'data: owned update\n\n')
                    self.wfile.flush()
                    time.sleep(.15)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        case = self.path.removeprefix('/?case=')
        if case not in CASES + ['control']:
            self.send_error(404)
            return
        field = '<textarea id=draft></textarea>'
        if case.endswith('-select'):
            field = '<select id=draft><option selected>A</option><option>B</option></select>'
        elif case.endswith('-checkbox'):
            field = '<input id=draft type=checkbox>'
        elif case.endswith('-editable'):
            field = '<div id=draft contenteditable></div>'
        elif case.endswith('-media'):
            field = '<video id=draft></video>'
        script = 'window.qaRoot=document;document.body.insertAdjacentHTML("afterbegin",' + json.dumps(field) + ')'
        if case not in ['plain', 'plain-scripted', 'pristine', 'closed-div-late']:
            host = 'taiga-fixture' if case.startswith('closed-custom') else 'span' if case == 'closed-span' else 'div'
            mode = 'open' if case == 'open-div' else 'closed'
            script = ('const host=document.createElement(' + json.dumps(host) + ');document.body.append(host);'
                      'window.qaRoot=host.attachShadow({mode:' + json.dumps(mode) + '});'
                      'qaRoot.innerHTML=' + json.dumps(field))
        if case == 'control':
            script = ''
        elif case == 'closed-custom-live':
            script += (';window.qaUpdateCount=0;window.qaUpdates=new EventSource("/owned-events");'
                       'qaUpdates.onmessage=()=>qaUpdateCount++')
        body = ('<!doctype html><meta charset=utf-8><title>TAIGA shadow memory ' + case + '</title>'
                '<h1>Owned memory fixture</h1><button id=done>Done</button>'
                '<script>window.qaDocumentToken=crypto.randomUUID();' + script + '</script>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def exercise(c, server, cases):
    c('settings', {'autoTranslate': False, 'sleepMinutes': 0})
    baseline = c('tabs', {})
    original = next(t['id'] for t in baseline if t['active'])
    base = f'http://127.0.0.1:{server.server_port}/?case='
    control = c('open', {'url': base + 'control'})['id']
    evaluate = lambda tab, text: c('evaluate', {'tab': tab, 'expression': text})
    report = {'build': c('status', {})['build'], 'cases': [], 'complete': False,
              'onlyLocalSyntheticState': True, 'physicalDevicesRequested': False}
    owned = [control]
    until(lambda: evaluate(control, 'document.readyState'), lambda s: s == 'complete')

    def row(tab):
        return next(t for t in c('tabs', {}) if t['id'] == tab)

    def state(tab):
        return evaluate(tab, '(()=>{const e=qaRoot.querySelector("#draft");return {'
                        'value:e.value??null,checked:e.checked??null,text:e.isContentEditable?e.textContent:null}})()')

    try:
        for case in cases:
            tab = c('open', {'url': base + case})['id']
            owned.append(tab)
            until(lambda: not row(tab)['loading'] and evaluate(tab, 'document.readyState==="complete"&&!!window.qaRoot'))
            token = evaluate(tab, 'qaDocumentToken')
            if case.endswith('-scripted'):
                evaluate(tab, 'qaRoot.querySelector("#draft").value=' + json.dumps(DRAFT) + ';true')
            elif case.endswith('-select'):
                evaluate(tab, 'qaRoot.querySelector("#draft").options[1].selected=true;true')
            elif case.endswith('-checkbox'):
                evaluate(tab, 'qaRoot.querySelector("#draft").checked=true;true')
            elif case.endswith('-editable'):
                evaluate(tab, 'qaRoot.querySelector("#draft").textContent=' + json.dumps(DRAFT) + ';true')
            elif case not in ['pristine', 'closed-custom-pristine', 'closed-custom-live',
                               'closed-div-pristine', 'closed-div-media', 'closed-div-late']:
                evaluate(tab, 'qaRoot.querySelector("#draft").focus();true')
                c('cdp', {'tab': tab, 'method': 'Input.insertText', 'params': {'text': DRAFT}})
            evaluate(tab, 'document.querySelector("#done").focus();true')
            before = state(tab)
            if case in ['plain', 'plain-scripted', 'open-div', 'closed-custom', 'closed-div', 'closed-span', 'closed-div-scripted']:
                assert before['value'] == DRAFT
            if case.endswith('-select'):
                assert before['value'] == 'B'
            if case.endswith('-checkbox'):
                assert before['checked'] is True
            if case.endswith('-editable'):
                assert before['text'] == DRAFT
            if case == 'closed-custom-live':
                until(lambda: evaluate(tab, 'qaUpdates.readyState===EventSource.OPEN && qaUpdateCount>0'))
            late_context = None
            if case == 'closed-div-late':
                frame = c('cdp', {'tab': tab, 'method': 'Page.getFrameTree'})['frameTree']['frame']['id']
                late_context = c('cdp', {'tab': tab, 'method': 'Page.createIsolatedWorld', 'params': {
                    'frameId': frame, 'worldName': 'TAIGA Memory'}})['executionContextId']
                # Own disposable fixture only: introduce a closed draft on the
                # second probe pass using the existing debugger world. No
                # production hook, website event, or timer is installed.
                c('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
                    'contextId': late_context, 'expression': '''
                    window.lateChecks=0;
                    Object.defineProperty(window,'onbeforeunload',{configurable:true,get(){
                      if(++window.lateChecks===2){
                        const host=document.createElement('div');document.body.append(host);
                        window.lateRoot=host.attachShadow({mode:'closed'});
                        lateRoot.innerHTML='<textarea></textarea>';
                        lateRoot.querySelector('textarea').value='taiga-owned-unsaved-draft';
                      }return null;
                    }});true''', 'returnByValue': True}})
            c('activate', {'tab': control})
            until(lambda: c('geometry', {'diagnostics': True})['toolbarBackdrop'],
                  lambda v: not v['capturePending'] and not v['captureInFlight'])
            time.sleep(.75)
            started = time.monotonic()
            trim = c('memory', {'operation': 'trim', 'tab': tab})
            elapsed = time.monotonic() - started
            action = next(x['action'] for x in trim['results'] if x['id'] == tab)
            live_updates = False
            if case == 'closed-custom-live':
                updates = evaluate(tab, 'qaUpdateCount') if action == 'protected' else None
                if updates is not None:
                    until(lambda: evaluate(tab, 'qaUpdateCount') > updates)
                    live_updates = True
            c('activate', {'tab': tab})
            until(lambda: not row(tab)['loading'] and evaluate(tab, 'document.readyState==="complete"&&!!window.qaRoot'))
            after = state(tab)
            same = evaluate(tab, 'qaDocumentToken') == token
            late = None
            if late_context is not None:
                try:
                    value = c('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
                        'contextId': late_context, 'expression': '({checks:window.lateChecks,value:window.lateRoot?.querySelector("textarea").value})',
                        'returnByValue': True}})
                    late = value.get('result', {}).get('value')
                except RuntimeError:
                    late = None  # A discarded fixture has lost this realm.
            expected = {'pristine': 'discarded', 'closed-div-pristine': 'discarded',
                        'closed-custom-pristine': 'frozen'}.get(case, 'protected')
            result = {'case': case, 'expectedAction': expected, 'action': action,
                      'sameDocument': same, 'statePreserved': after == before, 'trimSeconds': elapsed,
                      'passed': action == expected and same == (expected != 'discarded') and after == before}
            if case == 'closed-custom-live':
                result['liveUpdatesContinued'] = live_updates
                result['passed'] &= live_updates
            if late_context is not None:
                result['lateProbePasses'] = late.get('checks', 0) if late else 0
                result['lateDraftPreserved'] = bool(late and late.get('value') == DRAFT)
                result['passed'] &= result['lateProbePasses'] >= 2 and result['lateDraftPreserved']
            report['cases'].append(result)
            print(json.dumps(result), flush=True)
            c('close', {'tab': tab})
            until(lambda: c('tabs', {}), lambda ts: all(t['id'] != tab for t in ts))
            owned.remove(tab)
        report['complete'] = True
    finally:
        for tab in reversed(owned):
            c('close', {'tab': tab})
            until(lambda: c('tabs', {}), lambda ts: all(t['id'] != tab for t in ts))
        c('activate', {'tab': original})
        report['originalSessionExact'] = c('tabs', {}) == baseline
        report['keychainUIBlocked'] = c('geometry', {})['keychainUIBlocked']
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--case', action='append', choices=CASES)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, foreground=True) as (c, _restart):
                proof = exercise(c, server, args.case or CASES)
        finally:
            server.shutdown()
    proof['cleanNativeShutdownChecked'] = True
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
        args.report.chmod(0o600)
    print(json.dumps({'complete': proof['complete'], 'cases': len(proof['cases']),
                      'originalSessionExact': proof['originalSessionExact']}), flush=True)
    assert proof['complete'] and proof['originalSessionExact'] and proof['keychainUIBlocked']
    assert all(row['passed'] for row in proof['cases']), 'Shadow memory state or ordinary memory release regressed'


if __name__ == '__main__':
    main()
