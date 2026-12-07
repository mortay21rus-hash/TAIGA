"""Real framed-page memory safety in disposable native data; synthetic values only."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Lock, Thread
from time import monotonic, sleep
from urllib.parse import parse_qs, urlsplit

from check_webrtc import native_test_profile, wait_for
from update_platform import inspect_app


class FrameFixture(BaseHTTPRequestHandler):
    ticks = Counter()
    tick_lock = Lock()

    @classmethod
    def count_ticks(cls, key, side):
        with cls.tick_lock:
            return cls.ticks[(key, side)]

    def log_message(self, *_):
        pass

    def do_GET(self):
        query = parse_qs(urlsplit(self.path).query)
        heartbeat = query.get('heartbeat', [''])[0]
        if urlsplit(self.path).path == '/tick':
            with self.tick_lock:
                self.ticks[(heartbeat, query['side'][0])] += 1
            self.send_response(204)
            self.end_headers()
            return
        mode = query.get('mode', ['plain'])[0]
        kind = query.get('kind', ['same'])[0]
        if self.path.startswith('/child'):
            extra = {
                'plain': '',
                'controlled': '<script>field.addEventListener("input",()=>field.defaultValue=field.value)</script>',
                'media': '<video></video>',
                'audio': '<script>window.ownedAudio=new AudioContext()</script>',
                'rtc': '<script>window.ownedPeer=new RTCPeerConnection({iceServers:[]})</script>',
                'rtc-closed': '<script>window.ownedPeer=new RTCPeerConnection({iceServers:[]});ownedPeer.close()</script>',
                'data': (Path(__file__).parent / 'fixtures/webrtc-loopback.html').read_text(),
                'unload': '<script>window.ownedUnload=e=>{e.preventDefault();e.returnValue=""};addEventListener("beforeunload",ownedUnload)</script>',
                'editable': '<div contenteditable>Owned editable</div>',
                'nested': '<iframe src="/child?mode=plain"></iframe>',
                'shadow-scripted': '<script>window.field=document.querySelector("#field");const host=document.createElement("div");document.body.append(host);host.attachShadow({mode:"closed"}).append(field);field.value="owned framed shadow draft"</script>',
                'shadow-pristine': '<script>window.field=document.querySelector("#field");const host=document.createElement("div");document.body.append(host);host.attachShadow({mode:"closed"}).append(field)</script>',
            }[mode]
            body = '<input id="field"><button id="done">Done</button>' + extra + '''
              <script>
              window.ownedStamp=Math.random();
              parent.postMessage({ownedChildReady:true},'*');
              addEventListener('message',async event=>{
                if(event.source!==parent || !event.data?.ownedMemory) return;
                const {ticket,operation}=event.data;
                if(operation==='seed') {
                  history.replaceState({owned:'frame-state'},'');
                  sessionStorage.setItem('owned-frame','frame-session');
                  scrollTo(0,1330);
                  if(MODE==='data') {
                    document.querySelectorAll('video,canvas,audio').forEach(node=>node.remove());
                    await taigaLoopback.start('data','loopback');
                  }
                }
                if(operation==='focus') field.focus();
                if(operation==='blur') done.focus();
                if(operation==='cleanup') {
                  removeEventListener('beforeunload',window.ownedUnload);
                  window.ownedPeer?.close(); await window.ownedAudio?.close();
                  if(MODE==='data') await taigaLoopback.stop();
                }
                const dataEcho=MODE==='data'&&operation!=='cleanup'&&taigaLoopback.peers.length>0 ? await taigaLoopback.ping() : false;
                parent.postMessage({ownedMemory:true,ticket,result:{stamp:ownedStamp,
                  value:field.value,history:history.state,session:sessionStorage.getItem('owned-frame'),
                  scroll:scrollY,ready:document.readyState,peer:window.ownedPeer?.connectionState,
                  nested:frames.length,dataEcho}},event.origin);
              });
              </script>'''.replace('MODE', json.dumps(mode))
        else:
            host = 'localhost' if 'cross' in kind else '127.0.0.1'
            child = f'http://{host}:{self.server.server_port}/child?mode={mode}'
            if heartbeat:
                child += '&heartbeat=' + heartbeat
            frame = '<iframe id="ownedFrame" src=' + json.dumps(child) + '></iframe>'
            if 'dynamic' in kind:
                mount = '<div id="host"></div>'
                create = '''window.ownedChild=document.createElement('iframe');ownedChild.src=CHILD;
                 const mount=KIND.includes('closed') ? document.querySelector('#host').attachShadow({mode:'closed'}) : document.body;
                 mount.append(ownedChild);window.ownedChildWindow=ownedChild.contentWindow;'''
            else:
                mount = '<div id="host"><template shadowrootmode="closed">' + frame + '</template></div>' if 'closed' in kind else frame
                create = '''window.ownedChild=document.querySelector('#ownedFrame');
                  if(ownedChild) window.ownedChildWindow=ownedChild.contentWindow;'''
                if kind in ('oversize', 'busy'):
                    mount += frame.replace('id="ownedFrame"', '') * (32 if kind == 'oversize' else 15)
            script = '''
              window.ownedStamp=Math.random();
              addEventListener('message',event=>{if(event.data?.ownedChildReady&&!window.ownedChildWindow) window.ownedChildWindow=event.source});
            '''
            rpc = '''
              window.askOwnedChild=operation=>new Promise((resolve,reject)=>{
                const ticket=Math.random();
                const timeout=setTimeout(()=>{removeEventListener('message',listener);reject(Error('Owned child did not answer'))},15000);
                const listener=event=>{
                  if(event.source===window.ownedChildWindow&&event.data?.ownedMemory&&event.data.ticket===ticket) {
                    clearTimeout(timeout);removeEventListener('message',listener);resolve(event.data.result);
                  }
                };
                addEventListener('message',listener);
                window.ownedChildWindow.postMessage({ownedMemory:true,ticket,operation},'*');
              });
            '''
            body = '<script>' + script + '</script><input id="rootDraft">' + mount + '<script>' + create.replace('CHILD', json.dumps(child)).replace('KIND', json.dumps(kind)) + rpc + '</script>'
        if heartbeat:
            side = 'child' if self.path.startswith('/child') else 'root'
            endpoint = '/tick?heartbeat=' + heartbeat + '&side=' + side
            body += '<script>setInterval(()=>fetch(' + json.dumps(endpoint) + ',{cache:"no-store"}),100)</script>'
        body = ('<!doctype html><meta charset=utf-8><title>TAIGA owned frame memory</title>'
                '<style>body{min-height:7000px}iframe{width:400px;height:220px}</style>' + body).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def trim_when_ready(c, tab):
    # Switching tabs can leave a short native browser command in flight. The
    # model skips those tabs before inspecting their documents. Check the actual
    # resulting decision once that admission guard stops reporting busy.
    deadline = monotonic() + 4
    while True:
        result = c('memory', {'operation': 'trim', 'tab': tab, 'diagnostics': True})['results'][0]
        if result.get('reason') != 'pending-operation':
            return result
        if monotonic() >= deadline:
            raise TimeoutError('The browser command did not settle before memory inspection')
        sleep(.02)


def check(c, origin, dynamic_freeze=False):
    c('settings', {'autoTranslate': False})
    baseline = c('tabs', {})
    control = next(row['id'] for row in baseline if row['active'])
    report = {'build': c('status', {})['build'], 'personalProfileTouched': False, 'cases': []}
    cases = [('dynamic-same', 'plain', True), ('dynamic-cross', 'plain', True),
             ('dynamic-closed-cross', 'plain', True),
             ('same', 'plain', False), ('cross', 'plain', False),
             ('closed-same', 'plain', False), ('closed-cross', 'plain', False),
             ('same', 'nested', False), ('cross', 'nested', False),
             ('same', 'rtc-closed', False), ('cross', 'rtc-closed', False),
             ('same', 'shadow-scripted', True), ('cross', 'shadow-scripted', True),
             ('same', 'shadow-pristine', False), ('cross', 'shadow-pristine', False),
             ('same', 'data', True), ('cross', 'data', True),
             ('root-draft', 'plain', True),
             ('same', 'controlled', True), ('cross', 'controlled', True),
             ('closed-cross', 'controlled', True), ('same', 'media', True),
             ('cross', 'media', True), ('cross', 'audio', True),
             ('same', 'rtc', True), ('cross', 'rtc', True),
             ('cross', 'unload', True), ('cross', 'editable', True),
             ('oversize', 'plain', True)]
    for kind, mode, protected in cases:
        tab = c('open', {'url': origin + f'/parent?kind={kind}&mode={mode}'})['id']
        external_session = None
        def row():
            return next(item for item in c('tabs', {}) if item['id'] == tab)
        def evaluate(expression):
            return c('evaluate', {'tab': tab, 'expression': expression})
        def child(operation):
            return evaluate('askOwnedChild(' + json.dumps(operation) + ')')
        def ready():
            wait_for(lambda: not row()['loading'] and evaluate(
                'document.readyState==="complete" && location.pathname==="/parent" && typeof askOwnedChild==="function" && !!window.ownedChildWindow'))
            wait_for(lambda: child('state')['ready'] == 'complete')
        try:
            ready()
            target = c('cdp', {'tab': tab, 'method': 'Target.getTargetInfo'})['targetInfo']['targetId']
            stamp = evaluate('ownedStamp')
            original = child('seed')
            if mode == 'shadow-scripted':
                assert original['value'] == 'owned framed shadow draft'
            if mode == 'controlled':
                child('focus')
                c('cdp', {'tab': tab, 'method': 'Input.insertText', 'params': {'text': 'owned frame draft'}})
                child('blur')
                assert child('state')['value'] == 'owned frame draft', 'The real child input fixture did not receive text'
            if mode == 'data':
                assert child('state')['dataEcho'], 'Owned data channel did not connect'
            if kind == 'root-draft':
                evaluate('document.querySelector("#rootDraft").focus();true')
                c('cdp', {'tab': tab, 'method': 'Input.insertText', 'params': {'text': 'owned root draft'}})
            if (kind, mode) == ('cross', 'controlled'):
                root_frame = c('cdp', {'tab': tab, 'method': 'Page.getFrameTree'})['frameTree']['frame']['id']
                frame_targets = c('cdp', {'tab': tab, 'method': 'Target.getTargets',
                    'params': {'filter': [{'type': 'iframe', 'exclude': False}, {'exclude': True}]}})['targetInfos']
                child_target = next(item['targetId'] for item in frame_targets if item.get('parentFrameId') == root_frame)
                external_session = c('cdp', {'tab': tab, 'method': 'Target.attachToTarget',
                    'params': {'targetId': child_target, 'flatten': True}})['sessionId']
            c('activate', {'tab': control})
            result = trim_when_ready(c, tab)
            action = result['action']
            freeze = dynamic_freeze and kind.startswith('dynamic') and mode == 'plain'
            expected = 'frozen' if freeze else 'protected' if protected else 'discarded'
            assert action == expected, f'{kind}/{mode}: expected {expected}, got {action} ({result.get("reason", "no diagnostic")})'
            if expected == 'protected':
                assert row()['live'] and not row()['discarded'] and not row()['frozen']
                assert evaluate('ownedStamp') == stamp and child('state')['stamp'] == original['stamp']
                if mode == 'controlled':
                    assert child('state')['value'] == 'owned frame draft'
                if mode == 'shadow-scripted':
                    assert child('state')['value'] == 'owned framed shadow draft'
                if mode == 'data':
                    assert child('state')['dataEcho'], 'Framed data connection stopped during trim'
                if kind == 'root-draft':
                    assert evaluate('document.querySelector("#rootDraft").value') == 'owned root draft'
                if external_session:
                    retained = c('cdp', {'tab': tab, 'sessionId': external_session, 'method': 'Runtime.evaluate',
                        'params': {'expression': 'ownedStamp', 'returnByValue': True}})
                    assert retained['result']['value'] == original['stamp'], 'An unrelated MCP attachment was detached'
                    report['existingMCPAttachmentPreserved'] = True
            elif freeze:
                assert row()['live'] and row()['frozen'] and not row()['discarded']
                c('activate', {'tab': tab})
                ready()
                assert evaluate('ownedStamp') == stamp and not evaluate('document.wasDiscarded')
                assert child('state') == original, f'{kind}: frozen child state changed'
                report['dynamicFrameDocumentsRetained'] = True
            else:
                assert row()['discarded']
                c('activate', {'tab': tab})
                ready()
                assert evaluate('document.wasDiscarded')
                assert c('cdp', {'tab': tab, 'method': 'Target.getTargetInfo'})['targetInfo']['targetId'] == target
                restored = child('state')
                assert restored['history'] == {'owned': 'frame-state'}, f'{kind}: child history.state lost'
                assert restored['session'] == 'frame-session', f'{kind}: child session storage lost'
                wait_for(lambda: child('state')['scroll'] == 1330)
            result = {'kind': kind, 'mode': mode, 'action': action, 'passed': True}
            report['cases'].append(result)
            print(json.dumps(result), file=__import__('sys').stderr, flush=True)
        finally:
            if external_session:
                c('cdp', {'tab': tab, 'method': 'Target.detachFromTarget', 'params': {'sessionId': external_session}})
            if row()['live'] and not row()['discarded']:
                child('cleanup')
            c('close', {'tab': tab})
            wait_for(lambda: all(item['id'] != tab for item in c('tabs', {})))
    racing = c('open', {'url': origin + '/parent?kind=busy&mode=plain'})['id']
    try:
        wait_for(lambda: not next(item for item in c('tabs', {}) if item['id'] == racing)['loading'])
        original_stamp = c('evaluate', {'tab': racing, 'expression': 'ownedStamp'})
        c('activate', {'tab': control})
        with ThreadPoolExecutor(max_workers=1) as pool:
            pending = pool.submit(c, 'memory', {'operation': 'trim', 'tab': racing})
            wait_for(lambda: c('memory', {})['inspecting'] and not pending.done())
            c('evaluate', {'tab': racing, 'expression': 'ownedChild.src=ownedChild.src;true'})
            result = pending.result(timeout=15)['results'][0]['action']
        assert result in ('changed', 'protected'), f'An in-flight child replacement was not rejected: {result}'
        current = next(item for item in c('tabs', {}) if item['id'] == racing)
        assert current['live'] and not current['discarded'] and not current['frozen']
        assert c('evaluate', {'tab': racing, 'expression': 'ownedStamp'}) == original_stamp
        report['inflightChildNavigationProtected'] = True
    finally:
        c('close', {'tab': racing})
        wait_for(lambda: all(item['id'] != racing for item in c('tabs', {})))
    c('activate', {'tab': control})
    assert c('tabs', {}) == baseline
    report.update(complete=True, originalSessionExact=True, keychainUIBlocked=c('geometry', {})['keychainUIBlocked'])
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), FrameFixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app) as (command, _restart):
                proof = check(command, f'http://127.0.0.1:{server.server_port}',
                              inspect_app(args.app).engine['features'].get('dynamicFrameFreeze') is True)
        finally:
            server.shutdown()
    proof['cleanNativeShutdownChecked'] = True
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof))
