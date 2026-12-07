"""Verify native capture state for an approved synthetic camera or microphone."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import time

from check_dzen_retry import tls_context
from check_webrtc import native_command, wait_for

HOST = 'chatgpt.com'
CAPTURE_HOST = 'capture.taiga.test'
TITLE = 'TAIGA capture lifecycle fixture'


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        button = '<button type="button" aria-label="Start voice conversation">Start</button>'
        if self.path == '/':
            button = '<form><textarea></textarea>' + button + '</form>'
        constraints = json.dumps({'audio' if self.server.device == 'microphone' else 'video': True})
        page = (f'<!doctype html><html lang="ru"><title>{TITLE}</title>{button}'
                f'<script>const constraints = {constraints};').encode() + b"""
        let stream;
        let error;
        document.querySelector('button').onclick = async () => {
          try { stream = await navigator.mediaDevices.getUserMedia(constraints); }
          catch (failure) { error = failure.name; }
        };
        window.trackState = () => {
          const track = stream?.getTracks()[0];
          return {state:track?.readyState ?? 'pending', fake:/fake/i.test(track?.label ?? ''), error};
        };
        window.measureAudio = async () => {
          const context = new AudioContext();
          try {
            const analyser = context.createAnalyser();
            const silent = context.createGain();
            silent.gain.value = 0;
            context.createMediaStreamSource(stream).connect(analyser).connect(silent).connect(context.destination);
            await context.resume();
            const samples = new Float32Array(analyser.fftSize);
            let peak = 0;
            for (let read = 0; read < 90; read++) {
              await new Promise(resolve => setTimeout(resolve, 25));
              analyser.getFloatTimeDomainData(samples);
              for (const sample of samples) peak = Math.max(peak, Math.abs(sample));
              if (peak > 0.01) break;
            }
            return peak;
          } finally {
            await context.close();
          }
        };
        window.stopFixture = () => {
          stream?.getTracks().forEach(track => track.stop());
          return trackState();
        };
        </script>"""
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(page)))
        self.end_headers()
        self.wfile.write(page)


def exercise(command, device):
    baseline = command('tabs', {})
    original, = [row['id'] for row in baseline if row['active']]
    report = {'build': command('status', {})['build']}
    owned = []

    def evaluate(tab, expression):
        return command('evaluate', {'tab':tab, 'expression':expression})

    def assistant():
        return command('miniapps', {})['assistant']

    def row(tab):
        return next(entry for entry in command('tabs', {}) if entry['id']==tab)

    def open_tab(url, wait_for_title=True):
        tab = command('open', {'url':url})['id']
        owned.append(tab)
        if wait_for_title:
            wait_for(lambda:evaluate(tab,'document.title')==TITLE)
        return tab

    def close_tab(tab):
        command('close', {'tab':tab})
        wait_for(lambda:all(entry['id']!=tab for entry in command('tabs', {})))
        owned.remove(tab)

    def capture_state(expected, seconds=2):
        deadline = time.monotonic()+seconds
        while time.monotonic() < deadline:
            value = assistant()
            if value['capturing'] == expected:
                break
            time.sleep(.1)
        return {'capturing':value['capturing'], 'voice':value['voice']}

    try:
        ordinary = open_tab(f'https://{CAPTURE_HOST}/capture')
        category = json.dumps('media-stream-mic' if device == 'microphone' else 'media-stream-camera')
        selector = r"""(() => {
          function find(root) {
            if (root.nodeType === 1 && root.localName === 'site-details-permission' &&
                root.category === CATEGORY) return root.shadowRoot?.querySelector('select');
            for (const child of root.shadowRoot?.children ?? []) { const match = find(child); if (match) return match; }
            for (const child of root.children) { const match = find(child); if (match) return match; }
            return null;
          }
          return find(document);
        })()""".replace('CATEGORY', category)
        for host in (HOST, CAPTURE_HOST):
            settings = open_tab(f'chrome://settings/content/siteDetails?site=https%3A%2F%2F{host}',
                                wait_for_title=False)
            wait_for(lambda:evaluate(settings,'Boolean('+selector+')'))
            assert evaluate(settings, '(()=>{const select='+selector+
                "; select.value='allow'; select.dispatchEvent(new Event('change',{bubbles:true})); return select.value;})()") == 'allow'
            close_tab(settings)

        panel = command('miniapps', {'operation':'open','id':'chatgpt','voice':False})['assistant']['tab']
        wait_for(lambda:evaluate(panel,'document.title')==TITLE)
        command('miniapps', {'operation':'open','id':'chatgpt','voice':True})
        wait_for(lambda:evaluate(panel,'trackState()').get('state')=='live')
        report['panelTrackIsSyntheticAndLive'] = evaluate(panel,'trackState()')['fake']
        report['panelWhileLive'] = capture_state(True)
        if device == 'microphone':
            measured = command('cdp', {'tab':panel,'method':'Runtime.evaluate','params':{
                'expression':'measureAudio()', 'awaitPromise':True,
                'returnByValue':True, 'userGesture':True}})
            report['microphoneSamplePeak'] = measured['result'].get('value')
            assert report['microphoneSamplePeak'] is not None and report['microphoneSamplePeak'] > 0.01
        assert evaluate(panel,'stopFixture()')['state']=='ended'
        report['panelAfterStop'] = capture_state(False)
        command('miniapps', {'operation':'close','id':'chatgpt'})
        wait_for(lambda:not assistant()['open'])

        command('activate', {'tab':ordinary})
        assert evaluate(ordinary, "document.querySelector('button').click(); true")
        wait_for(lambda:evaluate(ordinary,'trackState()').get('state')=='live')
        assert evaluate(ordinary,'trackState()')['fake']
        command('activate', {'tab':original})
        decision, = command('memory', {'operation':'trim','tab':ordinary})['results']
        report['ordinaryTrimWhileLive'] = decision['action']
        if decision['action']=='protected':
            assert row(ordinary)['live']
            assert evaluate(ordinary,'stopFixture()')['state']=='ended'
            def trim_released():
                results=command('memory',{'operation':'trim','tab':ordinary})['results']
                return results and results[0]['action']=='suspension_requested'
            wait_for(trim_released)
            wait_for(lambda:not row(ordinary)['live'])
            report['ordinaryTrimAfterStop'] = 'unloaded'
    finally:
        for tab in reversed(owned[:]):
            close_tab(tab)
        command('activate', {'tab':original})
        report['originalTabsExact'] = command('tabs', {})==baseline
        print(json.dumps(report, indent=2), flush=True)
    assert report['originalTabsExact']
    assert report['panelTrackIsSyntheticAndLive']
    assert report['panelWhileLive']=={'capturing':True,'voice':'active'}
    assert report['panelAfterStop']=={'capturing':False,'voice':'idle'}
    assert report['ordinaryTrimWhileLive']=='protected'
    assert report['ordinaryTrimAfterStop']=='unloaded'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--device', choices=('camera','microphone'), default='camera')
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-capture-lifecycle-') as tmp, \
            ThreadingHTTPServer(('127.0.0.1',0),Fixture) as server:
        context, spki = tls_context(Path(tmp),(HOST,CAPTURE_HOST))
        server.device = args.device
        server.socket = context.wrap_socket(server.socket,server_side=True)
        thread = Thread(target=server.serve_forever,daemon=True)
        thread.start()
        launch = [
            f'--host-resolver-rules=MAP {HOST} 127.0.0.1:{server.server_port},MAP {CAPTURE_HOST} 127.0.0.1:{server.server_port},MAP * ~NOTFOUND',
            f'--ignore-certificate-errors-spki-list={spki}',
            '--no-proxy-server','--disable-quic','--use-fake-device-for-media-stream',
        ]
        try:
            with native_command(args.app,launch) as command:
                exercise(command, args.device)
        finally:
            server.shutdown()
            thread.join()


if __name__=='__main__':
    main()
