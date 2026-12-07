"""Real native trim: pristine autofocus can release; drafts and edits stay protected."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
import time
from urllib.parse import parse_qs, urlsplit

from check_webrtc import native_test_profile

CASES = [
    'input-empty', 'input-default', 'textarea-empty', 'textarea-default',
    'select-default', 'checkbox-default', 'radio-default', 'open-shadow', 'closed-shadow',
    'dirty-input', 'dirty-textarea', 'dirty-select', 'dirty-checkbox',
    'trusted-controlled', 'trusted-blurred', 'editable-empty', 'closed-custom',
]
PRISTINE = set(CASES[:9])


def until(read, accept=bool, seconds=25):
    deadline = time.monotonic() + seconds
    last = None
    while time.monotonic() < deadline:
        try:
            last = read()
            if accept(last):
                return last
        except (RuntimeError, KeyError):
            pass
        time.sleep(.08)
    raise AssertionError('Owned autofocus fixture did not settle: ' + str(last)[:200])


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        case = parse_qs(urlsplit(self.path).query).get('case', ['control'])[0]
        if case not in CASES + ['control']:
            self.send_error(404)
            return
        field = '<input id=field autofocus>'
        if case == 'input-default':
            field = '<input id=field autofocus value=original>'
        elif case in ['textarea-empty', 'dirty-textarea']:
            field = '<textarea id=field autofocus></textarea>'
        elif case == 'textarea-default':
            field = '<textarea id=field autofocus>original</textarea>'
        elif case in ['select-default', 'dirty-select']:
            field = '<select id=field autofocus><option selected>A</option><option>B</option></select>'
        elif case in ['checkbox-default', 'dirty-checkbox']:
            field = '<input id=field type=checkbox autofocus>'
        elif case == 'radio-default':
            field = '<input id=field type=radio name=group autofocus>'
        elif case == 'editable-empty':
            field = '<div id=field contenteditable tabindex=0></div>'
        script = 'window.qaField=document.querySelector("#field");'
        if case in ['open-shadow', 'closed-shadow', 'closed-custom']:
            host = 'taiga-owned-host' if case == 'closed-custom' else 'div'
            mode = 'open' if case == 'open-shadow' else 'closed'
            field = '<' + host + ' id=host></' + host + '>'
            script = ('const root=document.querySelector("#host").attachShadow({mode:' + json.dumps(mode) + '});'
                      'root.innerHTML="<textarea id=field></textarea>";window.qaField=root.querySelector("#field");')
        if case == 'control':
            field = ''
            script = ''
        else:
            script += 'qaField.focus();'
        if case in ['trusted-controlled', 'trusted-blurred']:
            script += 'qaField.addEventListener("input",e=>{e.target.defaultValue=e.target.value});'
        body = ('<!doctype html><meta charset=utf-8><title>TAIGA autofocus ' + case + '</title>'
                + field + '<button id=done>Done</button><script>window.qaDocumentToken=crypto.randomUUID();'
                + script + '</script>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def exercise(c, server):
    c('settings', dict(autoTranslate=False, sleepMinutes=0))
    original = c('tabs', {})
    selected = next(t['id'] for t in original if t['active'])
    report = dict(build=c('status', {})['build'], cases=[], complete=False,
                  onlyOwnedSyntheticState=True, personalProfileTouched=False)
    owned = []
    ev = lambda tab, text: c('evaluate', dict(tab=tab, expression=text))
    row = lambda tab: next(t for t in c('tabs', {}) if t['id'] == tab)
    base = f'http://127.0.0.1:{server.server_port}/?case='
    control = c('open', dict(url=base + 'control'))['id']
    owned.append(control)
    until(lambda: not row(control)['loading'])
    state = '''(()=>({value:qaField.value??null,checked:qaField.checked??null,
        text:qaField.isContentEditable?qaField.textContent:null}))()'''
    try:
        for case in CASES:
            tab = c('open', dict(url=base + case))['id']
            owned.append(tab)
            until(lambda: not row(tab)['loading'] and ev(tab,
                  'document.readyState==="complete"&&!!window.qaField&&qaField.getRootNode().activeElement===qaField'))
            token = ev(tab, 'qaDocumentToken')
            if case in ['dirty-input', 'dirty-textarea']:
                ev(tab, 'qaField.value="owned-unsaved-draft";true')
            elif case == 'dirty-select':
                ev(tab, 'qaField.options[1].selected=true;true')
            elif case == 'dirty-checkbox':
                ev(tab, 'qaField.checked=true;true')
            elif case in ['trusted-controlled', 'trusted-blurred']:
                c('cdp', dict(tab=tab, method='Input.insertText', params=dict(text='owned-trusted-draft')))
                if case == 'trusted-blurred':
                    ev(tab, 'document.querySelector("#done").focus();true')
            before = ev(tab, state)
            c('activate', dict(tab=control))
            action = c('memory', dict(operation='trim', tab=tab))['results'][0]['action']
            sleeping = row(tab).get('discarded') is True
            c('activate', dict(tab=tab))
            until(lambda: not row(tab)['loading'] and not row(tab).get('discarded') and ev(tab, '!!window.qaField'))
            after = ev(tab, state)
            same = ev(tab, 'qaDocumentToken') == token
            passed = (action == 'discarded' and sleeping and not same) if case in PRISTINE else (action == 'protected' and same)
            passed = passed and before == after
            result = dict(case=case, expectedRelease=case in PRISTINE, action=action,
                          nativeDiscarded=sleeping, sameDocument=same, statePreserved=before == after,
                          passed=passed)
            report['cases'].append(result)
            print(json.dumps(result), flush=True)
            c('close', dict(tab=tab))
            until(lambda: all(t['id'] != tab for t in c('tabs', {})))
            owned.remove(tab)
        report['complete'] = True
    finally:
        for tab in reversed(owned):
            if any(t['id'] == tab for t in c('tabs', {})):
                c('close', dict(tab=tab))
        until(lambda: [t['id'] for t in c('tabs', {})] == [t['id'] for t in original])
        c('activate', dict(tab=selected))
        report['originalSessionExact'] = [(t['id'],t['url'],t['pinned']) for t in c('tabs', {})] == [(t['id'],t['url'],t['pinned']) for t in original]
        report['keychainUIBlocked'] = c('geometry', {})['keychainUIBlocked']
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with native_test_profile(args.app, foreground=True) as (c, _):
            report = exercise(c, server)
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)
    report['cleanNativeShutdownChecked'] = True
    args.report.write_text(json.dumps(report, indent=2) + '\n')
    args.report.chmod(0o600)
    assert report['complete'] and report['originalSessionExact'] and report['keychainUIBlocked']
    assert all(x['passed'] for x in report['cases']), 'Native autofocus eligibility did not match safe release expectations'


if __name__ == '__main__':
    main()
