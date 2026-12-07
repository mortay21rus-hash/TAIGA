"""Exercise explicit Dzen recovery in real nested HTTPS documents with no public traffic."""
import argparse
import base64
from collections import Counter
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import ssl
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Thread
from time import time
from urllib.parse import parse_qs, urlsplit

from check_video_frames import OVERLAY, wait
from check_webrtc import native_command

HOSTS = ('yandex.kz', 'yandex-video.naydex.net', 'dzen.ru', 'static.dzeninfra.ru', 'outside.test')
CASES = {'1': 'repair', '2': 'healthy', '3': 'foreign', '4': 'menu', '6': 'no-player', '7': 'processing', '8': 'late-load'}


def embed_id(case):
    return 'vTaiga' + case


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        host = self.headers['Host'].split(':', 1)[0]
        request = urlsplit(self.path)
        path = request.path
        if path == '/event':
            self.server.actions.append(request.query)
            self.send_response(204)
            self.end_headers()
            return
        if host == 'yandex.kz' and path == '/owned-held-image.gif':
            self.server.imageRequested.set()
            if not self.server.releaseImage.wait(10):
                self.send_error(503)
                return
            image = base64.b64decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7')
            self.send_response(200)
            self.send_header('Content-Type', 'image/gif')
            self.send_header('Content-Length', str(len(image)))
            self.end_headers()
            self.wfile.write(image)
            return
        if host in ('yandex.kz', 'outside.test') and path.startswith('/video/preview/'):
            case = CASES.get(path.rsplit('/', 1)[1], 'offsite')
            page = f'<iframe src="https://yandex-video.naydex.net/player?case={case}"></iframe>'
            if case == 'late-load':
                page += '<img src="/owned-held-image.gif" alt="">'
        elif host == 'yandex-video.naydex.net' and path == '/player':
            case = parse_qs(request.query)['case'][0]
            source = 'outside.test' if case == 'foreign' else 'dzen.ru'
            page = f'<iframe src="https://{source}/embed/{embed_id(case)}?autoplay=1"></iframe>'
        elif host in ('dzen.ru', 'outside.test') and path.startswith('/embed/'):
            case = path.rsplit('/', 1)[1].removeprefix('vTaiga')
            if request.query != 'autoplay=1':
                self.send_error(400)
                return
            self.server.loads[case] += 1
            if case not in ('healthy', 'no-player') and self.server.loads[case] == 1:
                self.send_response(302)
                self.send_header('Location', f'https://static.dzeninfra.ru/owned-missing?case={case}')
                self.send_header('Cache-Control', 'no-store')
                self.end_headers()
                return
            page = OVERLAY.replace('<script>', '<script type="text/javascript">\n'
                'if (window.credentialless === ' + ('false' if case == 'healthy' else 'true') + ') {', 1)
            page = page.replace('</script>', '}</script>', 1)
            if case == 'processing':
                page = page.replace('data-status="ready" data-loading="false"', 'data-status="error" data-loading="true"')
            if case == 'late-load':
                self.server.releaseImage.set()
                page = page.replace('<script type="text/javascript">', '<script>setTimeout(() => {', 1)
                page = page.replace('</script>', '}, 900);</script>', 1)
        elif host == 'static.dzeninfra.ru' and path == '/owned-missing':
            case = parse_qs(request.query)['case'][0]
            self.server.missing[case] += 1
            self.send_error(404)
            return
        else:
            self.send_error(404)
            return
        body = ('<!doctype html><meta charset=utf-8><title>TAIGA Dzen retry fixture</title><body>' + page).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def tls_context(directory, hosts=HOSTS):
    certificate, key = directory / 'cert.pem', directory / 'key.pem'
    config = directory / 'openssl.cnf'
    config.write_text('[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n'
        '[dn]\nCN=' + hosts[0] + '\n[ext]\nsubjectAltName=' + ','.join('DNS:' + host for host in hosts) + '\n')
    subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1',
                    '-config',str(config),'-out',str(certificate),'-keyout',str(key)],
                   stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True)
    public_key = subprocess.check_output(['openssl','x509','-in',str(certificate),'-pubkey','-noout'])
    spki = subprocess.check_output(['openssl','pkey','-pubin','-outform','DER'], input=public_key)
    fingerprint = base64.b64encode(sha256(spki).digest()).decode()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    return context, fingerprint


def check(command, server):
    command('settings', {'autoTranslate': False})
    original = command('tabs', {})
    owned = []
    report = {'build': int(command('status', {})['build']), 'cases': {}}

    def open_page(path, host='yandex.kz'):
        tab = command('open', {'url': f'https://{host}/video/preview/{path}'})['id']
        owned.append(tab)
        assert wait(lambda:command('evaluate', {'tab':tab, 'expression':'document.title'}) == 'TAIGA Dzen retry fixture')
        return tab

    def translate(tab, operation):
        return command('video_translation', {'tab':tab, 'operation':operation})

    def failed(tab, operation):
        try:
            translate(tab, operation)
        except RuntimeError:
            return True
        return False

    try:
        repair = open_page('1')
        assert wait(lambda:server.missing['repair']==1)
        assert failed(repair, 'status') and server.loads['repair']==1
        report['cases']['passiveStatusDidNotReload'] = True
        outcome = translate(repair, 'translate')
        assert outcome['phase']=='translated' and outcome['liveVoice'] is True
        assert server.loads['repair']==2
        report['cases']['public404RetriedExactlyOnce'] = True

        healthy = open_page('2')
        assert wait(lambda:translate(healthy, 'status').get('phase')=='ready')
        assert translate(healthy, 'translate')['phase']=='translated'
        assert server.loads['healthy']==1
        report['cases']['healthyFrameStayedOrdinary'] = True

        for path, host, name in [('3','yandex.kz','foreign'),('5','outside.test','offsite')]:
            foreign = open_page(path, host)
            assert wait(lambda:server.missing[name]==1)
            assert failed(foreign, 'translate') and server.loads[name]==1
            report['cases'][name+'Rejected'] = True

        empty = open_page('6')
        assert wait(lambda:server.loads['no-player']==1)
        assert failed(empty, 'translate') and server.loads['no-player']==1
        report['cases']['http200WithoutVideoDidNotReload'] = True

        processing = open_page('7')
        assert wait(lambda:server.missing['processing']==1)
        previous = list(server.actions)
        assert translate(processing, 'translate')['phase']=='processing'
        assert server.loads['processing']==2 and server.actions==previous
        report['cases']['automaticTranslationWasNotToggled'] = True

        menu = open_page('4')
        assert wait(lambda:server.missing['menu']==1)
        assert translate(menu, 'menu')['phase']=='ready'
        assert wait(lambda:'autoplay=1=menu' in server.actions)
        assert server.loads['menu']==2
        report['cases']['toolbarMenuRetried'] = True

        late = open_page('8')
        assert server.imageRequested.wait(3) and wait(lambda:server.missing['late-load']==1)
        started = time()
        try:
            outcome = translate(late, 'translate')
        finally:
            assert any(event['tab'] == late and event['phase'] == 'committed' and event['time'] > started
                       for event in command('diagnostics', {})), 'The main load must finish during the translation command'
        assert outcome['phase']=='translated' and outcome['liveVoice'] is True
        assert server.loads['late-load']==2
        report['cases']['mainLoadCompletionKeptSameDocumentTranslation'] = True
        return report
    finally:
        for tab in reversed(owned):
            command('close', {'tab':tab})
            assert wait(lambda:all(t['id']!=tab for t in command('tabs',{})))
        assert command('tabs', {})==original


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-dzen-https-') as temporary:
        with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            context, fingerprint = tls_context(Path(temporary))
            server.socket = context.wrap_socket(server.socket, server_side=True)
            server.loads, server.missing, server.actions = Counter(), Counter(), []
            server.imageRequested, server.releaseImage = Event(), Event()
            Thread(target=server.serve_forever, daemon=True).start()
            mappings = ','.join(f'MAP {host} 127.0.0.1:{server.server_port}' for host in HOSTS)
            launch = [f'--host-resolver-rules={mappings},MAP * ~NOTFOUND',
                      f'--ignore-certificate-errors-spki-list={fingerprint}',
                      '--no-proxy-server', '--disable-quic']
            try:
                with native_command(args.app, launch) as command:
                    report = check(command, server)
            finally:
                server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report), flush=True)


if __name__=='__main__':
    main()
