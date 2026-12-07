"""Exercise native tab and mini-app discard and background delivery on loopback."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from subprocess import check_output
from threading import Event, Thread
from time import monotonic, sleep
from urllib.parse import urlsplit

from check_retained_memory import discard_when_idle
from check_translation_switch import until
from check_webrtc import native_test_profile
from update_platform import executable_owners, inspect_app


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == '/events':
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.end_headers()
            try:
                self.wfile.write(b'data: ready\n\n')
                self.wfile.flush()
                if self.server.deliver.wait(30):
                    self.wfile.write(b'data: incoming-call\n\n')
                    self.wfile.flush()
                self.server.stop.wait(10)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if path.startswith('/received/'):
            self.server.receipts.add(path.removeprefix('/received/'))
            self.send_response(204)
            self.end_headers()
            return
        if path == '/worker.js':
            script = b'''self.onpush = event => event.waitUntil(
              self.registration.showNotification('TAIGA local memory check', {tag:'memory-check'})
                .then(() => self.registration.getNotifications({tag:'memory-check'}))
                .then(notifications => {
                  if (notifications.length !== 1) throw Error('Notification not found');
                  notifications[0].close();
                  return fetch('/received/worker-notification');
                }));'''
            self.send_response(200)
            self.send_header('Content-Type', 'text/javascript')
            self.send_header('Content-Length', str(len(script)))
            self.end_headers()
            self.wfile.write(script)
            return
        page = b'''<!doctype html><meta charset=utf-8><title>Idle page memory</title>
        <main style="height:6000px"><textarea id="draft"></textarea></main>
        <script>window.ownedDocument = crypto.randomUUID();</script>'''
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(page)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(page)


def renderer_rss(app):
    [owner] = executable_owners(app)
    total = 0
    for row in check_output(['/bin/ps', '-ax', '-o', 'ppid=,rss=,command='], text=True).splitlines():
        parent, rss, executable = row.split(maxsplit=2)
        if int(parent) == owner and '--type=renderer' in executable:
            total += int(rss)
    return round(total / 1024, 2)


def exercise(command, restart, server, app, idle_minutes):
    command('settings', {'autoTranslate': False, 'sleepMinutes': idle_minutes or 0})
    origin = f'http://127.0.0.1:{server.server_port}'
    control = next(row['id'] for row in command('tabs', {}) if row['active'])

    def mini_row(key):
        return next(row for row in command('miniapps', {})['apps'] if row['id'] == key)

    def add_mini(name):
        rows = command('miniapps', {'operation': 'add', 'title': name, 'url': origin + '/' + name})['apps']
        return next(row['id'] for row in rows if row['title'] == name)

    def open_mini(key):
        command('miniapps', {'operation': 'open', 'id': key})
        return mini_row(key)['tab']

    def tab_row(tab):
        return next(row for row in command('tabs', {}) if row['id'] == tab)

    def evaluate(tab, expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def cdp(tab, method, **params):
        return command('cdp', {'tab': tab, 'method': method, 'params': params})

    def history(tab):
        value = cdp(tab, 'Page.getNavigationHistory')
        return value['currentIndex'], [(row['id'], row['url']) for row in value['entries']]

    def ready(tab):
        until(lambda: evaluate(tab, 'document.readyState === "complete" && Boolean(window.ownedDocument)'),
              'Website document did not load')

    def trim(tab):
        rows = command('memory', {'operation': 'trim', 'tab': tab, 'diagnostics': True})['results']
        assert len(rows) == 1, rows
        return rows[0]['action']

    mini = add_mini('idle-mini')
    panel = add_mini('visible-mini')
    assert not mini_row('max')['live'], 'Never-opened messenger was started'
    tab = open_mini(mini)
    ready(tab)
    target = cdp(tab, 'Target.getTargetInfo')['targetInfo']['targetId']
    before = evaluate(tab, '''history.pushState({route:2}, '', '#step');
        sessionStorage.setItem('test', 'persisted'); scrollTo(0, 1700);
        window.ownedHeap = new Uint8Array(64 * 1024 * 1024); ownedHeap.fill(9);
        [ownedDocument, scrollY, navigator.userAgentData.mobile]''')
    trail = history(tab)
    assert before[1:] == [1700, True] and trail[0] == 1 and len(trail[1]) == 2
    lead = open_mini(panel)
    mini_hidden = monotonic()
    ready(lead)
    ordinary = command('open', {'url': origin + '/ordinary'})['id']
    ready(ordinary)
    evaluate(ordinary, 'window.ownedHeap = new Uint8Array(64 * 1024 * 1024); ownedHeap.fill(4); true')
    command('activate', {'tab': control})
    tab_hidden = monotonic()
    before_rss = renderer_rss(app)

    report = {'build': command('status', {})['build'], 'idleMinutes': idle_minutes}
    if idle_minutes:
        pending = {'tab': (tab_hidden, lambda: tab_row(ordinary)['discarded']),
                   'miniApp': (mini_hidden, lambda: mini_row(mini).get('discarded', False))}
        while pending:
            for name, (hidden, discarded) in list(pending.items()):
                elapsed = monotonic() - hidden
                if discarded():
                    elapsed = monotonic() - hidden
                    assert elapsed >= idle_minutes * 60 - 1, (name, elapsed)
                    report[name + 'Seconds'] = round(elapsed, 2)
                    del pending[name]
                else:
                    assert elapsed < idle_minutes * 60 + 75, (name, elapsed, mini_row(mini), tab_row(ordinary))
            if pending:
                sleep(2)
    else:
        last_action = None

        def mini_discarded():
            nonlocal last_action
            last_action = trim(tab)
            return last_action == 'discarded'

        try:
            until(mini_discarded, 'Hidden mini-app did not discard its renderer', timeout=8)
        except AssertionError as error:
            raise AssertionError(f'{error}. Last decision: {last_action}') from error
        discard_when_idle(lambda: trim(ordinary))
        assert trim(lead) == 'protected', 'A visible mini-app was not protected'

    assert mini_row(mini)['discarded'] and tab_row(ordinary)['discarded']
    sleep(1)
    report.update(rendererRSSBeforeMiB=before_rss, rendererRSSAfterMiB=renderer_rss(app))
    assert open_mini(mini) == tab
    ready(tab)
    until(lambda: evaluate(tab, 'scrollY') == 1700, 'Mini-app scroll did not return')
    assert evaluate(tab, '''document.wasDiscarded && ownedDocument !== ''' + json.dumps(before[0]) + ''' &&
        typeof window.ownedHeap === 'undefined' && sessionStorage.getItem('test') === 'persisted' &&
        history.state.route === 2 && navigator.userAgentData.mobile''')
    assert cdp(tab, 'Target.getTargetInfo')['targetInfo']['targetId'] == target
    restored_trail = history(tab)
    assert restored_trail == trail, (trail, restored_trail)
    command('activate', {'tab': ordinary})
    ready(ordinary)
    assert evaluate(ordinary, 'document.wasDiscarded && typeof ownedHeap === "undefined"')
    report.update(ordinaryHeapReleased=True, miniAppHeapReleased=True, miniAppHistorySessionAndScroll=True)
    if idle_minutes:
        return report

    evaluate(tab, 'history.back(); true')
    until(lambda: evaluate(tab, 'location.hash') == '', 'Mini-app Back did not work after waking')
    evaluate(tab, 'history.forward(); true')
    until(lambda: evaluate(tab, 'history.state?.route') == 2, 'Mini-app Forward lost the saved state')
    open_mini(panel)
    discard_when_idle(lambda: trim(tab))
    assert history(tab) == trail
    assert not mini_row(mini)['visible'] and not mini_row(mini)['discarded']

    for kind, receiver in [('mini', tab), ('tab', ordinary)]:
        assert evaluate(receiver, f'''window.channel = new EventSource('/events');
            channel.onmessage = event => fetch('/received/{kind}-' + event.data); true''')
    until(lambda: {'mini-ready', 'tab-ready'} <= server.receipts, 'Background connections did not open')
    command('activate', {'tab': control})
    assert trim(tab) == 'protected' and trim(ordinary) == 'protected', 'A signaling page was suspended'
    server.deliver.set()
    until(lambda: {'mini-incoming-call', 'tab-incoming-call'} <= server.receipts,
          'A background receiver missed its incoming call event')
    assert not mini_row(mini)['visible'] and not tab_row(ordinary)['active']
    evaluate(tab, "channel.close(); document.querySelector('#draft').focus(); true")
    cdp(tab, 'Input.insertText', text='Unsaved message')
    assert trim(tab) == 'protected' and evaluate(tab, "document.querySelector('#draft').value") == 'Unsaved message'

    messenger = open_mini('max')
    ready(messenger)
    messenger_token = evaluate(messenger, 'ownedDocument')
    command('miniapps', {'operation': 'hide', 'id': 'max'})
    assert not mini_row('max')['visible'] and evaluate(messenger, 'ownedDocument') == messenger_token
    assert trim(messenger) == 'protected'
    permissions = cdp(messenger, 'TAIGA.sitePermissions')
    cdp(messenger, 'TAIGA.sitePermissions', operation='update', origin=permissions['origin'],
        key='notifications', value='allow')
    assert evaluate(messenger, 'Notification.permission') == 'granted'
    notify_tab = command('open', {'url': origin + '/notified-tab'})['id']
    ready(notify_tab)
    command('activate', {'tab': control})
    assert trim(notify_tab) == 'protected', 'A site with notification permission was suspended'
    command('events', {'tab': messenger, 'start': True})
    cdp(messenger, 'ServiceWorker.enable')
    assert evaluate(messenger, '''navigator.serviceWorker.register('/worker.js')
        .then(() => navigator.serviceWorker.ready).then(() => true)''')

    def registration():
        events = command('events', {'tab': messenger})
        return next((row['registrationId'] for event in events
                     if event['method'] == 'ServiceWorker.workerRegistrationUpdated'
                     for row in event['params']['registrations']
                     if row['scopeURL'] == origin + '/'), None)

    until(registration, 'The fixture worker did not register')
    cdp(messenger, 'ServiceWorker.deliverPushMessage', origin=origin, registrationId=registration(), data='Owned push')
    until(lambda: 'worker-notification' in server.receipts, 'Background worker notification was not delivered')
    assert not mini_row('max')['visible']
    restart()
    ready(messenger)
    assert mini_row('max')['live'] and not mini_row('max')['visible']
    assert not mini_row(mini)['live'], 'An ordinary website started after restart'
    command('miniapps', {'operation': 'close', 'id': 'max'})
    until(lambda: not mini_row('max')['live'], 'Explicit messenger unload had no effect')
    restart()
    assert not mini_row('max')['live'], 'Explicit unload did not disable messenger startup'
    report.update(backgroundWake=True, hiddenCallSignalReceived=True, localPushNotificationDelivered=True, draftPreserved=True,
                  usedMessengerRestoredInBackground=True, explicitUnloadSurvivesRestart=True)
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--idle-minutes', type=int, choices=[5, 15, 30])
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        server.deliver, server.stop, server.receipts = Event(), Event(), set()

        def prepare(profile):
            # Use a stock messaging slot with an owned address. The isolated
            # browser must not contact a production account during the check.
            catalog = {'version': 1, 'apps': [{'id': 'max', 'title': 'Local messenger',
                      'url': f'http://127.0.0.1:{server.server_port}/messenger'}]}
            (profile / 'miniapps-agent.json').write_text(json.dumps(catalog))

        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, prepare_profile=prepare, foreground=True) as (command, restart):
                report = exercise(command, restart, server, inspect_app(args.app), args.idle_minutes)
        finally:
            server.stop.set()
            server.shutdown()
    report['cleanNativeExit'] = True
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report))
