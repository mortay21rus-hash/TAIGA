"""Verify a real packaged AdGuard filter, without adding or disabling a rule."""
import argparse
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import sys
from threading import Thread
import time
from uuid import uuid4

from check_webrtc import native_test_profile, wait_for

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from taiga_update import write_json

IDENTITY = 'bgnkhhnnamicmpeenaelnjfhikgbkllg'


def check(command, expected_version):
    # The extension's own feedback API is filtered to this one owned tab.
    # A blocked request alone cannot identify which extension blocked it.
    # This helper is self-contained; all CDP sessions have browser-context ownership.
    selected = next(t['id'] for t in command('tabs', {}) if t['active'])
    package = next(e for e in command('extensions', {})['extensions'] if e['id'] == IDENTITY)
    assert package['enabled'] and package['version'] == expected_version
    base = Path(package['path']).resolve(strict=True)
    manifest = json.loads((base / 'manifest.json').read_text())
    tab = session = None
    fixture_path = '/taiga-adguard-native-' + uuid4().hex

    class Fixture(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path != fixture_path:
                self.send_error(404)
                return
            body = '<!doctype html><meta charset=utf-8><title>Проверка TAIGA</title><p>Проверка фильтра</p>'.encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(body)

    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    cleanup = ExitStack()
    cleanup.callback(server.server_close)
    cleanup.callback(server.shutdown)
    cleanup.callback(command, 'activate', {'tab': selected})
    Thread(target=server.serve_forever, daemon=True).start()
    fixture_url = f'http://127.0.0.1:{server.server_port}' + fixture_path

    def cdp(method, params=None, attached=False):
        args = {'tab': tab, 'method': method, 'params': params or {}}
        if attached:
            args['sessionId'] = session
        return command('cdp', args)

    def worker(expression):
        value = cdp('Runtime.evaluate', {'expression': expression, 'awaitPromise': True,
                    'returnByValue': True}, attached=True)
        assert not value.get('exceptionDetails'), 'AdGuard worker evaluation failed'
        return value.get('result', {}).get('value')

    try:
        tab = command('open', {'url': 'https://www.iana.org/domains/reserved'})['id']
        cleanup.callback(command, 'close', {'tab': tab})
        wait_for(lambda: command('evaluate', {'tab': tab, 'readOnly': True, 'expression':
            'location.hostname === "www.iana.org" && !!document.body && '
            'performance.getEntriesByType("navigation")[0]?.responseStatus === 200'}))
        # The public positive control can have a restrictive connect-src policy.
        # Make the actual filter request from our own page with no CSP instead.
        command('navigate', {'tab': tab, 'url': fixture_url})
        wait_for(lambda: command('evaluate', {'tab': tab, 'readOnly': True, 'expression':
            'location.href === ' + json.dumps(fixture_url) + ' && !!document.body && '
            'performance.getEntriesByType("navigation")[0]?.responseStatus === 200'}))
        target = cdp('Target.getTargetInfo')['targetInfo']
        context = target.get('browserContextId')
        assert context, 'Refuse a global worker lookup'

        def workers():
            return [t for t in cdp('Target.getTargets', {'filter': [{}]})['targetInfos']
                    if t['type'] == 'service_worker' and t.get('browserContextId') == context
                    and t['url'].startswith('chrome-extension://' + IDENTITY + '/')]

        if not workers():
            cdp('ServiceWorker.enable')
            cdp('ServiceWorker.startWorker', {'scopeURL': 'chrome-extension://' + IDENTITY + '/'})
        targets = wait_for(workers)
        assert len(targets) == 1
        session = cdp('Target.attachToTarget', {'targetId': targets[0]['targetId'], 'flatten': True})['sessionId']
        cleanup.callback(cdp, 'Target.detachFromTarget', {'sessionId': session})
        wait_for(lambda: worker("typeof chrome !== 'undefined' && chrome.runtime?.id") == IDENTITY)
        enabled = worker('chrome.declarativeNetRequest.getEnabledRulesets()')
        window = cdp('Browser.getWindowForTarget', {'targetId': target['targetId']})['windowId']
        candidates = worker('chrome.tabs.query({windowId:' + str(window) + '}).then(t=>t.map(x=>({id:x.id,url:x.url})))')
        owned = [t['id'] for t in candidates if t['url'] == fixture_url]
        assert len(owned) == 1, 'Owned native target must map uniquely to an extension tab'
        started = int(time.time() * 1000)
        url = 'https://ad.doubleclick.net/taiga-public-filter-probe-' + uuid4().hex
        command('events', {'tab': tab, 'start': True, 'clear': True})
        cleanup.callback(command, 'events', {'tab': tab, 'stop': True, 'clear': True})
        fetched = command('evaluate', {'tab': tab, 'expression':
            'fetch(' + json.dumps(url) + ',{mode:"no-cors",credentials:"omit",'
            'cache:"no-store",referrerPolicy:"no-referrer"})'
            '.then(r=>({resolved:true,status:r.status})).catch(e=>({error:e.name}))'})
        events = []
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            events.extend(command('events', {'tab': tab, 'clear': True}))
            if any(e['method'] == 'Network.loadingFailed' for e in events):
                break
            time.sleep(.05)
        events.extend(command('events', {'tab': tab, 'stop': True, 'clear': True}))
        ids = {e['params']['requestId'] for e in events if e['method'] == 'Network.requestWillBeSent'
               and e['params']['request']['url'] == url}
        failures = [e['params']['errorText'] for e in events if e['method'] == 'Network.loadingFailed'
                    and e['params']['requestId'] in ids]
        matches = worker('chrome.declarativeNetRequest.getMatchedRules({tabId:' + str(owned[0])
                         + ',minTimeStamp:' + str(started) + '})')
        verified = []
        for item in matches['rulesMatchedInfo']:
            rule = item['rule']
            resource = next((r for r in manifest['declarative_net_request']['rule_resources']
                             if r['id'] == rule['rulesetId'] and r['id'] in enabled), None)
            if not resource:
                continue
            path = (base / resource['path']).resolve(strict=True)
            assert path.is_relative_to(base)
            definitions = json.loads(path.read_text())
            definition = next((r for r in definitions if r['id'] == rule['ruleId']), None)
            if (definition and definition['action']['type'] == 'block'
                    and definition['condition'].get('urlFilter') == '||ad.doubleclick.net^'):
                verified.append({'ruleset': rule['rulesetId'], 'ruleId': rule['ruleId'],
                                 'packagedAction': 'block', 'packagedURLFilter': '||ad.doubleclick.net^'})
        report = {'build': command('status', {})['build'], 'extensionVersion': package['version'],
                  'packed': not package['unpacked'], 'safeHTTPSPositiveControlPassed': True,
                  'requestMadeFromOwnedPageWithoutCSP': True,
                  'enabledRuleSets': enabled,
                  'testHost': 'ad.doubleclick.net', 'fetchResult': fetched,
                  'ownedRequestFailures': failures, 'actualPackagedRuleMatches': verified,
                  'rulesAddedRemovedOrDisabled': False, 'credentialsSentToTestHost': False}
        assert fetched == {'error': 'TypeError'} and 'net::ERR_BLOCKED_BY_CLIENT' in failures, report
        assert verified, 'No actual enabled vendor block rule was reported for the owned request'
        return report
    finally:
        # ExitStack attempts every cleanup, even if an earlier CDP cleanup fails.
        cleanup.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--package', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    package = args.package.resolve(strict=True)
    manifest = json.loads((package / 'manifest.json').read_text())
    assert manifest['version'] and manifest['manifest_version'] == 3

    def prepare(profile):
        assert all(not p.is_symlink() for p in package.rglob('*'))
        target = profile / 'Extensions' / IDENTITY
        shutil.copytree(package, target, ignore=shutil.ignore_patterns('_metadata'))
        write_json(profile / 'extensions.json', [str(target)])

    with native_test_profile(args.app, prepare_profile=prepare) as (command, _restart):
        command('settings', {'autoTranslate': False})
        wait_for(lambda: any(e['id'] == IDENTITY and e['enabled']
                             for e in command('extensions', {})['extensions']))
        report = check(command, manifest['version'])
    write_json(args.report, report)
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
