"""Respond to the real native unsaved-page sheet through local browser control."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread

from check_webrtc import native_test_profile, wait_for


PAGE = b'''<!doctype html><html lang="ru"><title>Owned unsaved page</title>
<label>Draft<textarea id="draft"></textarea></label><script>
globalThis.documentIdentity = crypto.randomUUID();
onbeforeunload = event => { event.preventDefault(); event.returnValue = ''; };
</script>'''


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(PAGE)))
        self.end_headers()
        self.wfile.write(PAGE)


def check(command, port):
    other = command('open', {'url': 'about:blank'})['id']

    def state(target=None):
        call = {'method': 'TAIGA.beforeUnload', 'params': {'operation': 'status'}}
        if target is not None:
            call['tab'] = target
        return command('cdp', call)

    assert not state()['open']
    tab = command('open', {'url': f'http://127.0.0.1:{port}/'})['id']

    def control(method, params=None, target=tab):
        return command('cdp', {'tab': target, 'method': method, 'params': params or {}})

    def respond(dialog, accept, target=tab):
        return control('TAIGA.beforeUnload', {'operation': 'respond',
                                              'dialogID': dialog['dialogID'], 'accept': accept}, target)

    def refused(work):
        try:
            work()
        except RuntimeError:
            return
        raise AssertionError('A wrong or expired decision was accepted')

    def page(expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def write_draft(text):
        snap = control('TAIGA.elements', {'operation': 'list', 'name': 'Draft'})
        field = next(n for n in snap['elements'] if n['name'] == 'Draft')
        control('TAIGA.elements', {'operation': 'fill', 'snapshot': snap['snapshot'], 'ref': field['ref'], 'text': text})
        assert page('navigator.userActivation.hasBeenActive')
        control('Page.disable')

    assert not state(tab)['open']
    try:
        original = wait_for(lambda: page('globalThis.documentIdentity'))
        write_draft('Owned unsent draft')
        command('window', {'hide': True})
        wait_for(lambda: command('geometry', {})['appHidden'])
        command('close', {'tab': tab})
        first = wait_for(lambda: (dialog := state())['open'] and dialog['ready'] and dialog)
        assert first['tab'] == tab and not first['reload']
        windowShownForWarning = not command('geometry', {})['appHidden']
        assert not state(other)['open']
        refused(lambda: respond(first, True, other))
        refused(lambda: respond(first, 'false'))
        refused(lambda: respond(first, 1))
        assert respond(first, False)['requested']
        wait_for(lambda: not state(tab)['open'])
        assert page('documentIdentity') == original and page("document.getElementById('draft').value") == 'Owned unsent draft'

        control('Page.reload')
        reload = wait_for(lambda: (dialog := state(tab))['open'] and dialog['ready'] and dialog)
        assert reload['reload'] and reload['dialogID'] != first['dialogID']
        refused(lambda: respond(first, True))
        assert state(tab)['dialogID'] == reload['dialogID']
        assert respond(reload, True)['requested']
        wait_for(lambda: (current := page('globalThis.documentIdentity')) and current != original)
        assert not state(tab)['open'] and page("document.getElementById('draft').value") == ''

        write_draft('Owned draft for explicit close')
        command('close', {'tab': tab})
        wait_for(lambda: (dialog := state(tab))['open'] and dialog['ready'])
        control('Page.handleJavaScriptDialog', {'accept': True})
        wait_for(lambda: all(t['id'] != tab for t in command('tabs', {})))
        assert not state(tab)['open'] and not command('geometry', {'diagnostics': True})['attachedSheetOpen']
    finally:
        if any(t['id'] == tab for t in command('tabs', {})):
            dialog = state(tab)
            if dialog['open'] and dialog['ready']:
                respond(dialog, False)
                wait_for(lambda: not state(tab)['open'])
            page('onbeforeunload = null')
    return {'build': int(command('status', {})['build']), 'draftPreservedOnCancel': True,
            'startedCloseWhileHidden': True, 'windowShownForNativeWarning': windowShownForWarning,
            'wrongTabAndStaleTokenRejected': True, 'explicitReloadCompleted': True,
            'lateRawCDPResponseClosedCorrectTab': True, 'ownedFixtureOnly': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, foreground=True) as (command, _):
                result = check(command, server.server_port)
        finally:
            server.shutdown()
    result['cleanNativeExit'] = True
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))
