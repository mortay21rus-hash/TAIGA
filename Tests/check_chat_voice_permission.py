"""Native ChatGPT permission denial and a stalled voice request on loopback."""
import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import time

from check_dzen_retry import tls_context
from check_webrtc import native_command

HOST = 'chatgpt.com'


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        page = b'''<!doctype html><html lang="ru"><meta charset="utf-8">
        <title>TAIGA owned voice permission test</title>
        <form><textarea></textarea>
        <button type="button" aria-label="Start voice conversation">Voice</button></form>
        <script>
        window.clicks = 0;
        document.querySelector('button').onclick = async () => {
          window.clicks++;
          window.result = 'voice requested';
        };
        </script>'''
        self.send_response(200)
        self.send_header('Content-Type','text/html; charset=utf-8')
        if self.path not in ('/observe', '/no-capture'):
            self.send_header('Permissions-Policy','microphone=()')
        self.send_header('Content-Length',str(len(page)))
        self.end_headers()
        self.wfile.write(page)


def wait(read, accept, seconds=10):
    last = None
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            last = read()
            if accept(last):
                return last
        except RuntimeError:
            pass
        time.sleep(.1)
    return last


def exercise(c):
    original_tabs = c('tabs', {})
    def state():
        return c('miniapps', {})['assistant']
    def js(expr):
        return c('evaluate', {'tab':panel, 'expression':expr})
    def open_voice():
        return c('miniapps', {'operation':'open', 'id':'chatgpt','voice':True})['assistant']

    panel = open_voice()['tab']
    assert wait(lambda:js('document.title'),lambda x:x=='TAIGA owned voice permission test') == 'TAIGA owned voice permission test'
    permission = js("navigator.permissions.query({name:'microphone'}).then(p=>p.state)")
    assert permission == 'denied', permission
    evidence = wait(lambda:js("({clicks: window.clicks, result: window.result})"),lambda x:x.get('result')=='voice requested')
    assert evidence == {'clicks':1,'result':'voice requested'}, evidence
    before = wait(state,lambda v:v['voice']=='microphoneDenied',6)
    try:
        changed = c('miniapps', {'operation':'open', 'id':'max'})['active']=='max'
    except RuntimeError:
        changed = False
    report = {'build':c('status',{})['build'], 'micPermission':permission,
              'clicks':evidence['clicks'],'state':before['voice'],
              'capturing':before['capturing'], 'switchToMax':changed}
    print(json.dumps(report),flush=True)
    assert report['micPermission']=='denied' and not report['capturing']
    assert report['state']=='microphoneDenied' and changed, 'A denied mic request must release the mini-app switch guard'
    c('cdp', {'tab':panel,'method':'Page.navigate','params':{'url':'https://chatgpt.com/observe'}})
    assert wait(lambda:js("location.pathname === '/observe' && document.readyState === 'complete'"), bool)
    assert js("navigator.permissions.query({name:'microphone'}).then(p=>p.state)") == 'prompt'
    open_voice()
    assert wait(state,lambda v:v['voice']=='requested')['voice']=='requested'
    assert js('window.clicks') == 1
    try:
        c('miniapps', {'operation':'open','id':'max'})
    except RuntimeError:
        pass
    else:
        raise AssertionError('An unresolved microphone request must still block hiding the panel')
    settings = c('open', {'url':'chrome://settings/content/siteDetails?site=https%3A%2F%2Fchatgpt.com'})['id']
    settings_element = r'''(() => {
      const descend = root => {
        if (root.nodeType === 1 && root.localName === 'site-details-permission' && root.category === 'media-stream-mic') return root;
        for (const child of root.shadowRoot?.children ?? []) { const found = descend(child); if (found) return found; }
        for (const child of root.children) { const found = descend(child); if (found) return found; }
        return null;
      };
      return descend(document)?.shadowRoot?.querySelector('select');
    })()'''
    def settings_js(expression):
        return c('evaluate', {'tab':settings,'expression':expression})
    assert wait(lambda:settings_js('Boolean('+settings_element+')'),bool), 'Settings did not expose a microphone control'
    options = settings_js('Array.from(('+settings_element+').options, option => option.value)')
    assert 'block' in options, options
    assert settings_js('(()=>{const select='+settings_element+
        "; select.value='block'; select.dispatchEvent(new Event('change',{bubbles:true})); return select.value;})()") == 'block'
    assert js("navigator.permissions.query({name:'microphone'}).then(p=>p.state)") == 'denied'
    assert wait(state,lambda v:v['voice']=='microphoneDenied')['voice']=='microphoneDenied'
    c('close', {'tab':settings})
    assert c('miniapps', {'operation':'open','id':'max'})['active']=='max'
    assert js('window.clicks') == 1
    c('miniapps', {'operation':'close','id':'max'})
    assert wait(lambda:c('tabs', {}),lambda tabs:tabs==original_tabs)==original_tabs
    print(json.dumps({'delayedDenialObserved':True,'stillPendingBeforeDenial':True,
                      'clicks':1,'originalTabsExact':True}),flush=True)

    # The site can accept the click and never start a media stream.
    c('miniapps', {'operation':'open', 'id':'chatgpt', 'voice':False})
    c('cdp', {'tab':panel,'method':'Page.navigate','params':{'url':'https://chatgpt.com/no-capture'}})
    assert wait(lambda:js("location.pathname === '/no-capture' && document.readyState === 'complete'"), bool)
    # Set only the disposable fixture's permission, with no real mic request.
    c('cdp', {'tab':panel,'method':'Browser.setPermission','params':{
        'origin':'https://chatgpt.com','permission':{'name':'microphone'},'setting':'granted'}})
    assert js("navigator.permissions.query({name:'microphone'}).then(p=>p.state)")=='granted'
    open_voice()
    assert wait(state,lambda v:v['voice']=='requested')['voice']=='requested'
    assert js('window.clicks') == 1
    timed_out = wait(state,lambda v:v['voice']=='timedOut',65)
    assert timed_out['voice']=='timedOut' and not timed_out['capturing'], timed_out
    c('miniapps', {'operation':'open', 'id':'max'})
    switched = wait(lambda:c('miniapps',{}),lambda value:value['active']=='max' and not value['assistant']['live'])
    assert switched['active']=='max' and not switched['assistant']['live'], switched
    c('miniapps', {'operation':'close', 'id':'max'})
    assert wait(lambda:c('tabs',{}),lambda rows:rows==original_tabs)==original_tabs
    print(json.dumps({'stalledRequestTimedOut':True,'closedBeforeSwitch':True,
                      'originalTabsExactAfterTimeout':True}),flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-chat-mic-') as tmp:
        with ThreadingHTTPServer(('127.0.0.1', 0),Fixture) as server:
            context,spki = tls_context(Path(tmp), (HOST,))
            server.socket = context.wrap_socket(server.socket,server_side=True)
            Thread(target=server.serve_forever,daemon=True).start()
            launch=[f'--host-resolver-rules=MAP {HOST} 127.0.0.1:{server.server_port},MAP * ~NOTFOUND',
                    f'--ignore-certificate-errors-spki-list={spki}', '--no-proxy-server','--disable-quic']
            try:
                with native_command(args.app, launch) as control:
                    exercise(control)
            finally:
                server.shutdown()


if __name__ == '__main__':
    main()
