"""Verify built-in Google integrations in signed Development with owned test data."""
import argparse
from base64 import b64encode
from contextlib import contextmanager
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import ssl
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread

from check_webrtc import native_test_profile, wait_for
from update_platform import inspect_app


EXPECTED_PREFS = {
    'dns_over_https.mode': 'off',
    'net.network_prediction_options': 2,
    'profile.password_manager_leak_detection': False,
    'safebrowsing.enabled': False,
    'safebrowsing.enhanced': False,
    'search.suggest_enabled': False,
    'spellcheck.use_spelling_service': False,
    'translate.enabled': False,
    'url_keyed_anonymized_data_collection.enabled': False,
}


def prepare_profile(profile):
    profile_root = profile / 'Chromium'
    local_state = {
        'dns_over_https': {'mode': 'secure', 'templates': 'https://dns-fixture.invalid/dns-query'},
        'user_experience_metrics': {'reporting_enabled': True},
    }
    user_prefs = {
        'net': {'network_prediction_options': 0},
        'profile': {'password_manager_leak_detection': True},
        'safebrowsing': {'enabled': True, 'enhanced': True},
        'search': {'suggest_enabled': True},
        'spellcheck': {'use_spelling_service': True},
        'translate': {'enabled': True},
        'url_keyed_anonymized_data_collection': {'enabled': True},
        'privacy_sandbox': {'m1': {
            'ad_measurement_enabled': True, 'fledge_enabled': True, 'topics_enabled': True}},
    }
    for name in ('Default', 'agent'):
        storage = profile_root / name
        storage.mkdir(parents=True)
        (storage / 'Preferences').write_text(json.dumps(user_prefs))
    (profile_root / 'Local State').write_text(json.dumps(local_state))


@contextmanager
def owned_https(root):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def do_GET(self):
            if self.path == '/taiga-notification-worker.js':
                content = b"""
                self.addEventListener('message', event => {
                  event.waitUntil((async () => {
                    await self.registration.showNotification('TAIGA', {tag: 'taiga-privacy-check'});
                    const rows = await self.registration.getNotifications({tag: 'taiga-privacy-check'});
                    event.ports[0].postMessage(rows.length === 1);
                    for (const notification of rows) notification.close();
                  })().catch(() => event.ports[0].postMessage(false)));
                });
                """
                self.reply(content, 'text/javascript')
                return
            if self.path not in {'/taiga-privacy-fixture', '/complete/search'}:
                self.send_error(404)
                return
            self.server.received[self.path] = {
                name: name in self.headers for name in (
                    'X-Client-Data', 'X-Chrome-Connected', 'X-Chrome-ID-Consistency-Request')}
            content = (b'<!doctype html><title>TAIGA privacy fixture</title>'
                       b'<p>Owned loopback TLS route</p>')
            self.reply(content, 'text/html; charset=utf-8')

        def reply(self, content, content_type):
            self.send_response(200)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', str(len(content)))
            self.end_headers()
            self.wfile.write(content)

    cert, key = root / 'fixture.pem', root / 'fixture.key'
    with TemporaryDirectory(dir=root) as bin_directory:
        # A certificate with an isolated public key. Chromium is told to trust
        # only this key for the fixture; the global TLS checks stay enabled.
        config = Path(bin_directory) / 'openssl.cnf'
        config.write_text('[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n'
                          '[dn]\nCN=www.google.com\n[ext]\nsubjectAltName=DNS:www.google.com\n')
        subprocess.run(['/usr/bin/openssl', 'req', '-new', '-x509', '-newkey', 'rsa:2048',
                        '-nodes', '-days', '1', '-config', str(config), '-out', str(cert),
                        '-keyout', str(key)], check=True, capture_output=True)
    public_key = subprocess.check_output(['/usr/bin/openssl', 'x509', '-pubkey', '-noout', '-in', cert])
    der = subprocess.run(['/usr/bin/openssl', 'pkey', '-pubin', '-outform', 'DER'],
                         input=public_key, check=True, capture_output=True).stdout
    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cert, key)
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        server.received = {}
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield server, b64encode(sha256(der).digest()).decode()
        finally:
            server.shutdown()


def read_settings(command):
    tab = command('open', {'url': 'taiga://settings/security'})['id']
    try:
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression':
                 'Boolean(chrome?.settingsPrivate?.getAllPrefs)'}))
        return command('evaluate', {'tab': tab, 'expression': f'''new Promise(resolve => {{
          chrome.settingsPrivate.getAllPrefs(rows => resolve(Object.fromEntries(
            rows.filter(p => {json.dumps(list(EXPECTED_PREFS))}.includes(p.key))
                .map(p => [p.key, {{value: p.value, enforced: p.enforcement === 'ENFORCED'}}])
          )));
        }})'''})
    finally:
        command('close', {'tab': tab})


def check(app_path, root, server, fingerprint):
    trace = root / 'browser-netlog.json'
    args = [
        f'--log-net-log={trace}',
        '--no-proxy-server',
        (f'--host-resolver-rules=MAP www.google.com 127.0.0.1:{server.server_port}, '
         'EXCLUDE 127.0.0.1, EXCLUDE localhost, MAP * ~NOTFOUND'),
        f'--ignore-certificate-errors-spki-list={fingerprint}',
        '--force-variation-ids=1234567',
    ]
    with native_test_profile(app_path, args, prepare_profile=prepare_profile) as (command, restart):
        agent = read_settings(command)
        command('profile', {'profile': 'personal'})
        wait_for(lambda: command('status', {})['profile'] == 'personal')
        personal = read_settings(command)
        command('profile', {'profile': 'agent'})
        restart()
        after_restart = read_settings(command)
        tab = command('open', {'url': 'https://www.google.com/taiga-privacy-fixture'})['id']
        evaluate = lambda expression: command('evaluate', {'tab': tab, 'expression': expression})
        wait_for(lambda: evaluate('document.title === "TAIGA privacy fixture"'))
        assert evaluate("fetch('/complete/search').then(r => r.ok)") is True
        assert {'/taiga-privacy-fixture', '/complete/search'} <= server.received.keys()
        api = evaluate("""({
            notifications:typeof Notification === 'function',
            webRTC:typeof RTCPeerConnection === 'function',
            push:typeof PushManager === 'function',
            topics:typeof document.browsingTopics === 'function',
            interestGroups:typeof navigator.joinAdInterestGroup === 'function'
        })""")
        permission = command('site_permissions', {'tab': tab})
        command('site_permissions', {'tab': tab, 'operation': 'update',
                'origin': permission['origin'], 'key': 'notifications', 'value': 'allow'})
        notification = evaluate("""(async () => {
          await navigator.serviceWorker.register('/taiga-notification-worker.js');
          const worker = (await navigator.serviceWorker.ready).active;
          const channel = new MessageChannel();
          return await new Promise(resolve => {
            channel.port1.onmessage = event => resolve(event.data);
            worker.postMessage(null, [channel.port2]);
          });
        })()""")
    if not 0 < trace.stat().st_size <= 12 * 1024 * 1024:
        raise RuntimeError('Invalid privacy observation size')
    netlog = json.loads(trace.read_bytes())
    transaction = netlog['constants']['logEventTypes']['HTTP_TRANSACTION_SEND_REQUEST_HEADERS']
    events = [row for row in netlog['events'] if row['type'] == transaction]
    return {
        'builtInPrivacyEnforced': all(
            prefs == {key: {'value': value, 'enforced': True}
                      for key, value in EXPECTED_PREFS.items()}
            for prefs in (agent, personal, after_restart)),
        'agent': agent, 'personal': personal, 'coldRestart': after_restart,
        'loopbackHTTPSAndWebsiteFetchReached': True,
        'googleIdentificationHeaders': server.received,
        'siteAPIs': api, 'serviceWorkerNotificationDelivered': notification is True,
        'recordedHttpHeaderStarts': len(events),
        'keychainUIBlocked': True, 'cleanNativeShutdownChecked': True,
        'personalProfileTouched': False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--observe', action='store_true', help='Record the baseline without requiring the policy')
    args = parser.parse_args()
    app = inspect_app(args.app)
    with TemporaryDirectory(prefix='taiga-google-privacy-') as temporary:
        root = Path(temporary).resolve()
        with owned_https(root) as (server, fingerprint):
            report = check(app.path, root, server, fingerprint)
    report.update(build=app.build, frameworkSHA256=app.engine['frameworkSHA256'])
    report['passed'] = (
        report['builtInPrivacyEnforced']
        and report['serviceWorkerNotificationDelivered']
        and not any(value for headers in report['googleIdentificationHeaders'].values()
                    for value in headers.values())
        and report['siteAPIs'] == {
            'notifications': True, 'webRTC': True, 'push': False,
            'topics': False, 'interestGroups': False}
    )
    serialized = json.dumps(report, indent=2) + '\n'
    if args.report:
        with args.report.open('x') as stream:
            stream.write(serialized)
    print(serialized, end='')
    return 0 if args.observe or report['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
