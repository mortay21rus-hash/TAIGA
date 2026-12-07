"""Verify retained tab sleeping through the normal browser memory command."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread

from check_translation_switch import until
from check_webrtc import native_test_profile


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        page = b"""<!doctype html><meta charset=utf-8><title>TAIGA retained memory</title>
        <main style="height:8000px"><input aria-label="Draft"></main>"""
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(page)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(page)


def discard_when_idle(trim):
    # A loaded page can still have browser-owned text-tool protocol work in
    # flight. The trimmer deliberately protects pending requests; require a
    # real discard after they settle, without weakening any activity guard.
    until(lambda: trim() == 'discarded',
          'Idle page was not discarded after pending protocol work settled', timeout=10)


def check(command, restart, origin):
    command('settings', {'autoTranslate': False})
    baseline = command('tabs', {})
    control = next(tab['id'] for tab in baseline if tab['active'])
    tab = command('open', {'url': origin + '/first'})['id']

    def activate(target):
        assert command('activate', {'tab': target})['id'] == target

    def row():
        return next(item for item in command('tabs', {}) if item['id'] == tab)

    def evaluate(expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def cdp(method, **params):
        return command('cdp', {'tab': tab, 'method': method, 'params': params})

    def ready(path):
        try:
            until(lambda: not row()['loading'] and
                  evaluate(f'document.readyState === "complete" && location.pathname === {json.dumps(path)}'),
                  f'{path} failed to load')
        except AssertionError as error:
            phases = [event.get('phase') for event in command('diagnostics', {}) if event.get('tab') == tab]
            raise AssertionError(f'{error}. Tab: {row()}, navigation phases: {phases}') from error

    def trail():
        result = cdp('Page.getNavigationHistory')
        return (result['currentIndex'], [(entry['id'], entry['url']) for entry in result['entries']])

    def trim():
        result = command('memory', {'operation': 'trim', 'tab': tab})
        assert len(result['results']) == 1, result
        return result['results'][0]['action']

    positions = []
    try:
        ready('/first')
        for path in ('/middle', '/last'):
            command('navigate', {'tab': tab, 'url': origin + path})
            ready(path)
        evaluate('history.replaceState({entry:"forward"},""); scrollTo(0,2300); true')
        evaluate('history.back()')
        ready('/middle')
        evaluate('history.replaceState({entry:"current"},""); true')
        history = trail()
        assert history[0] == 1 and len(history[1]) == 3
        target = cdp('Target.getTargetInfo')['targetInfo']['targetId']
        assert trim() == 'protected'

        for position in (1500, 2640):
            assert evaluate(f'scrollTo(0,{position}); scrollY') == position
            activate(control)
            discard_when_idle(trim)
            assert row()['live'] and row()['discarded']
            assert trim() == 'discarded'
            activate(tab)
            ready('/middle')
            assert not row()['discarded']
            assert evaluate('document.wasDiscarded && history.state.entry === "current"')
            assert cdp('Target.getTargetInfo')['targetInfo']['targetId'] == target
            assert trail() == history
            until(lambda: evaluate('scrollY') == position, 'Latest scroll did not return')
            positions.append(position)
            evaluate('history.forward()')
            ready('/last')
            assert evaluate('history.state.entry') == 'forward'
            until(lambda: evaluate('scrollY') == 2300, 'Forward entry scroll did not return')
            evaluate('history.back()')
            ready('/middle')

        before_restart = trail()
        assert evaluate('scrollTo(0,3440); scrollY') == 3440
        activate(control)
        discard_when_idle(trim)
        restart()
        assert not row()['live'] and not row()['discarded']
        assert next(item['id'] for item in command('tabs', {}) if item['active']) == control
        activate(tab)
        ready('/middle')
        after_restart = trail()
        assert after_restart[0] == before_restart[0]
        assert [url for _, url in after_restart[1]] == [url for _, url in before_restart[1]]
        until(lambda: evaluate('scrollY') == 3440, 'Cold restart lost the last scroll checkpoint')
        evaluate('history.forward()')
        ready('/last')
        evaluate('history.back()')
        ready('/middle')

        evaluate('document.querySelector("input").focus()')
        cdp('Input.insertText', text='retained draft')
        activate(control)
        assert trim() == 'protected'
        assert evaluate('document.querySelector("input").value') == 'retained draft'
        assert not row()['discarded']
        for method in ('TAIGA.discardInactive', 'TAIGA.wakeDiscarded', 'TAIGA.freezeInactive', 'TAIGA.flushMemoryState'):
            try:
                cdp(method, url=origin + '/middle', entryCount=3)
            except RuntimeError as error:
                assert 'режим экономии памяти' in str(error)
            else:
                raise AssertionError(f'{method} is reachable through public CDP')
    finally:
        command('close', {'tab': tab})
        until(lambda: command('tabs', {}) == baseline, 'Original session did not match')
    return {'build': command('status', {})['build'], 'sameTabAndHistory': True,
            'rapidScrollAfterWake': positions, 'forwardScrollAfterWake': 2300,
            'coldRestartHistory': True, 'coldRestartScroll': 3440,
            'draftProtected': True, 'publicCDPDenied': True, 'originalSessionExact': True}


def check_single_entry(command, restart, origin):
    """A replaceState SPA must release its document without losing native PageState."""
    command('settings', {'autoTranslate': False})
    baseline = command('tabs', {})
    control = next(row['id'] for row in baseline if row['active'])
    tab = command('open', {'url': origin + '/single'})['id']
    state = {'route': 'one', 'filter': {'enabled': False, 'text': 'Тайга'}, 'rows': [0, 7, None]}

    def row():
        return next(item for item in command('tabs', {}) if item['id'] == tab)

    def evaluate(expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def cdp(method, **params):
        return command('cdp', {'tab': tab, 'method': method, 'params': params})

    def ready():
        until(lambda: not row()['loading'] and evaluate(
            'document.readyState === "complete" && location.pathname === "/single"'),
            'Single-entry fixture did not finish loading')

    def trim():
        return command('memory', {'operation': 'trim', 'tab': tab})['results'][0]['action']

    def select(target):
        command('activate', {'tab': target})

    positions = []
    try:
        ready()
        evaluate('history.replaceState(' + json.dumps(state) + ', ""); sessionStorage.setItem("owned", "single-session"); true')
        assert len(cdp('Page.getNavigationHistory')['entries']) == 1
        target = cdp('Target.getTargetInfo')['targetInfo']['targetId']
        assert trim() == 'protected', 'Selected single-entry page was discarded'
        command('tabs', {'operation': 'pin', 'tab': tab, 'pinned': True})
        select(control)
        assert trim() == 'protected' and row()['live'], 'Pinned single-entry page was discarded'
        command('tabs', {'operation': 'pin', 'tab': tab, 'pinned': False})
        for position in (1870, 2750):
            select(tab)
            evaluate('window.ownedHeap = new Uint8Array(32 * 1024 * 1024); ownedHeap.fill(13); true')
            assert evaluate(f'scrollTo(0,{position}); scrollY') == position
            select(control)
            discard_when_idle(trim)
            assert row()['live'] and row()['discarded'] and not row()['frozen']
            assert trim() == 'discarded'
            select(tab)
            ready()
            assert evaluate('document.wasDiscarded && typeof window.ownedHeap === "undefined"'), 'The old document heap was retained'
            assert cdp('Target.getTargetInfo')['targetInfo']['targetId'] == target
            assert len(cdp('Page.getNavigationHistory')['entries']) == 1
            assert evaluate('history.state') == state, 'Single-entry native history.state was lost'
            assert evaluate('sessionStorage.getItem("owned")') == 'single-session'
            until(lambda: evaluate('scrollY') == position, 'Single-entry scroll checkpoint was lost')
            positions.append(position)

        evaluate('document.querySelector("input").focus(); true')
        cdp('Input.insertText', text='owned single-entry draft')
        select(control)
        assert trim() == 'protected' and not row()['discarded']
        assert evaluate('document.querySelector("input").value') == 'owned single-entry draft'
        # The existing portable cold-session contract stores addresses, not
        # arbitrary history.state. Test its URL/scroll/session-storage contract.
        evaluate('document.querySelector("input").value = ""; document.querySelector("input").defaultValue = ""; true')
        select(tab)
        command('navigate', {'tab': tab, 'url': origin + '/single'})
        ready()
        evaluate('history.replaceState(' + json.dumps(state) + ', ""); scrollTo(0,3190); true')
        select(control)
        discard_when_idle(trim)
        restart()
        assert not row()['live'] and not row()['discarded']
        select(tab)
        ready()
        assert len(cdp('Page.getNavigationHistory')['entries']) == 1
        assert evaluate('sessionStorage.getItem("owned")') == 'single-session'
        until(lambda: evaluate('scrollY') == 3190, 'Cold single-entry scroll was lost')
    finally:
        command('close', {'tab': tab})
        select(control)
        until(lambda: command('tabs', {}) == baseline, 'Single-entry check changed the original session')
    return {'build': command('status', {})['build'], 'singleEntryStateAndControllerRetained': True,
            'documentHeapReleased': True, 'singleEntryScrollAfterWake': positions,
            'singleEntrySessionStorageRetained': True, 'selectedPinnedAndDraftProtected': True,
            'singleEntryColdURLAndScrollRetained': True, 'coldHistoryStateClaimed': False,
            'originalSessionExact': True, 'personalProfileTouched': False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--single-entry', action='store_true')
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app) as (command, restart):
                run = check_single_entry if args.single_entry else check
                proof = run(command, restart, f'http://127.0.0.1:{server.server_port}')
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof))
