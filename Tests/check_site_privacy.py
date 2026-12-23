"""Cross-site privacy regression in an isolated signed app. No public test service."""
import argparse
import json
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import urlsplit

from check_google_service_privacy import owned_https
from check_webrtc import native_test_profile, wait_for
from update_platform import inspect_app


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        self.server.received[(self.headers['Host'], path)] = {
            'cookie': 'fixture=yes' in self.headers.get('Cookie', ''),
            'referrer': self.headers.get('Referer', ''),
            'gpc': self.headers.get('Sec-GPC', ''),
            'hints': any(k in self.headers for k in (
                'Sec-CH-UA-Arch', 'Sec-CH-UA-Full-Version-List', 'Sec-CH-UA-Platform-Version')),
        }
        self.send_response(200)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Accept-CH', 'Sec-CH-UA-Arch, Sec-CH-UA-Full-Version-List, Sec-CH-UA-Platform-Version')
        if path == '/set':
            self.send_header('Set-Cookie', 'fixture=yes; Path=/; Secure; SameSite=None')
        self.send_header('Content-Type', 'text/html')
        self.end_headers()
        self.wfile.write(b'<!doctype html><title>Privacy fixture</title><body>test</body>')

        if path == '/embed':
            self.wfile.write(b"""<script>
              let isolated;
              try { isolated = localStorage.getItem('id') === null; }
              catch (e) { isolated = e.name === 'SecurityError'; }
              const c = document.createElement('canvas'), t = c.getContext('2d');
              t.fillStyle = '#45859c'; t.fillRect(0,0,c.width,c.height);
              t.font = '22px Helvetica'; t.fillStyle = '#eee'; t.fillText('Embedded content',8,44);
              parent.postMessage({isolated, pixels:c.toDataURL()}, '*');
            </script>""")

    do_POST = do_GET


EMBED = r"""new Promise((resolve,reject) => {
  const iframe = document.createElement('iframe');
  const timeout = setTimeout(()=>reject(Error('frame timeout')), 8000);
  function received(event) {
    if (event.source !== iframe.contentWindow || event.origin !== 'https://other.test') return;
    removeEventListener('message',received); clearTimeout(timeout);
    iframe.remove(); resolve(event.data);
  }
  addEventListener('message',received);
  iframe.src = 'https://other.test/embed'; document.body.append(iframe);
})"""


PROBE = r"""(async () => {
  const hash = async data => Array.from(new Uint8Array(
    await crypto.subtle.digest('SHA-256', data))).join('');
  const draw = c => {
    const t = c.getContext('2d');
    t.fillStyle='#7798c4'; t.fillRect(0,0,290,96);
    t.fillStyle='#123456'; t.font='24px Helvetica';
    t.fillText('TAIGA privacy test', 8, 41);
    return t;
  };
  const cv = document.createElement('canvas'), t = draw(cv);
  const bytes = () => t.getImageData(0,0,300,150).data;
  const png = await hash(new TextEncoder().encode(cv.toDataURL()));
  const blob = await hash(await (await new Promise(r=>cv.toBlob(r))).arrayBuffer());
  const workerURL = URL.createObjectURL(new Blob([
    'onmessage=async()=>{const c=new OffscreenCanvas(300,150);const t=('+
    draw.toString()+')(c);postMessage(await ('+hash.toString()+')(t.getImageData(0,0,300,150).data))}'
  ], {type:'text/javascript'}));
  const worker = new Worker(workerURL);
  const offscreen = await new Promise((ok,fail) => {
    worker.onmessage = event => ok(event.data); worker.onerror = fail; worker.postMessage(0);
  });
  worker.terminate(); URL.revokeObjectURL(workerURL);
  const ctx = new OfflineAudioContext(1, 8192, 44100), osc = ctx.createOscillator();
  osc.connect(ctx.destination); osc.start();
  const audio = await hash((await ctx.startRendering()).getChannelData(0));
  const gl = document.createElement('canvas').getContext('webgl');
  const ext = gl?.getExtension('WEBGL_debug_renderer_info');
  const gpu = await navigator.gpu?.requestAdapter();
  const ua = await navigator.userAgentData.getHighEntropyValues(['architecture','platformVersion','model']);
  return {pixels:await hash(bytes()), png, blob, audio, offscreen,
    webgl:!!ext && gl.getParameter(ext.UNMASKED_RENDERER_WEBGL)==='WebKit WebGL' &&
      gl.getParameter(ext.UNMASKED_VENDOR_WEBGL)==='WebKit',
    gpu:!gpu || !(gpu.info.vendor || gpu.info.architecture || gpu.info.device || gpu.info.description),
    cores:navigator.hardwareConcurrency<=8, gpc:navigator.globalPrivacyControl===true,
    ua:!(ua.architecture || ua.model || ua.platformVersion),
    stable:await hash(bytes())===await hash(bytes())};
})()"""


def fixture(profile):
    cache = profile / 'ThreatProtection'
    cache.mkdir()
    (cache / 'trackers.txt').write_text(
        "# Title: HaGeZi's Multi LIGHT - basic protection\n# Number of entries: 1\nblocked.test\n")


def check(app, root, server, fingerprint):
    server.RequestHandlerClass = Handler
    args = ['--no-proxy-server', f'--host-resolver-rules=MAP * 127.0.0.1:{server.server_port}',
            f'--ignore-certificate-errors-spki-list={fingerprint}']
    with native_test_profile(app, args, prepare_profile=fixture) as (command, restart):
        def open_site(url):
            tab = command('open', {'url': url})['id']

            def evaluate(expression):
                return command('evaluate', {'tab': tab, 'expression': expression})

            wait_for(lambda: evaluate('document.title==="Privacy fixture"'))
            return evaluate

        def fetch(site):
            return first(f"""fetch('https://{site}',{{mode:'no-cors',credentials:'include',
              referrerPolicy:'unsafe-url'}}).then(()=>true,()=>false)""")

        opened = open_site('https://other.test/set')
        assert opened('document.cookie.includes("fixture=yes")')
        assert opened("localStorage.setItem('id','first-party'); localStorage.getItem('id')==='first-party'")
        first = open_site('https://alpha.test/page?x=1&gclid=delete&x=2#ok')
        report = {'clean': first('location.search+location.hash') == '?x=1&x=2#ok'}
        report['control'] = fetch('other.test/check') and fetch('notblocked.test/keep')
        report['firstParty'] = opened('fetch("/self").then(r=>r.ok)') and server.received['other.test','/self']['cookie']
        cross = server.received['other.test', '/check']
        report['thirdPartyBlocked'] = not cross['cookie']
        report['originOnly'] = cross['referrer'] == 'https://alpha.test/'
        report['gpcHeader'] = cross['gpc'] == '1'
        report['hintsReduced'] = not server.received['other.test','/self']['hints']
        for target in ('mc.yandex.ru', 'www.google-analytics.com', 'connect.facebook.net',
                       'www.facebook.com', 'ad.doubleclick.net', 'pagead2.googlesyndication.com',
                       'sub.blocked.test', 'fpjs.io', 'localhost', '127.0.0.1'):
            path = '/en_US/fbevents.js' if target == 'connect.facebook.net' else '/tr/'
            report[target] = not fetch(target + path) and (target, path) not in server.received
        youtube = open_site('https://youtu.be/video?si=remove&t=42')
        report['youtube'] = youtube('location.search') == '?t=42'
        signed = open_site('https://other.test/pay?signature=abc&gclid=keep')
        report['signed'] = signed('location.search') == '?signature=abc&gclid=keep'
        second = open_site('https://beta.test/page')
        frames = [first(EMBED), first(EMBED), second(EMBED)]
        report['frameStorage'] = all(f['isolated'] for f in frames)
        report['frameNoise'] = frames[0]['pixels'] == frames[1]['pixels'] != frames[2]['pixels']
        probes = [first(PROBE), first(PROBE), second(PROBE)]
        restart()
        probes.append(open_site('https://alpha.test/page')(PROBE))
        report['repeat'] = probes[0] == probes[1]
        for name in ('webgl', 'gpu', 'cores', 'gpc', 'ua', 'stable'):
            report[name] = all(row[name] for row in probes)
        for surface in ('pixels', 'png', 'blob', 'offscreen', 'audio'):
            report[surface] = len({row[surface] for row in probes}) == 3
        return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    app = inspect_app(parser.parse_args().app)
    with TemporaryDirectory() as folder, owned_https(Path(folder)) as (server, fingerprint):
        checks = check(app.path, Path(folder), server, fingerprint)
    print(json.dumps(dict(build=app.build, frameworkSHA256=app.engine['frameworkSHA256'],
                          passed=all(checks.values()), checks=checks)))
    if not all(checks.values()):
        raise SystemExit(1)
