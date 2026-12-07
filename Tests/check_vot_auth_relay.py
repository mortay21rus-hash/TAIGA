"""Private OAuth relay in Development Agent, synthetic popup/code and intercepted authorize/callback only."""
import argparse
import base64
import importlib.util
import json
import os
import pathlib
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlencode
from vot_native_context import extension_context, evaluate_isolated

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--report', type=pathlib.Path, required=True)
parser.add_argument('--main-agent', action='store_true', help='Use only the agent profile of the already-running main app')
args = parser.parse_args()
source = pathlib.Path(__file__).resolve().parents[1]
expected = pathlib.Path.home() / ('Library/Application Support/TAIGA/control.json' if args.main_agent else 'Library/Application Support/TAIGA Development/control.json')
control = pathlib.Path(os.environ.get('TAIGA_CONTROL_FILE', expected)).resolve()
if control != expected.resolve(): raise SystemExit('Only the explicitly selected TAIGA control file is permitted')
os.environ['TAIGA_CONTROL_FILE'] = str(control)
spec = importlib.util.spec_from_file_location('taiga_mcp', source / 'Scripts/taiga_mcp.py')
client = importlib.util.module_from_spec(spec); spec.loader.exec_module(client)
c = client.command
assert c('status', {})['profile'] == 'agent'
baseline = {key: c(key, {}) for key in ['tabs', 'settings', 'extensions']}
selected = next(t['id'] for t in baseline['tabs'] if t['active'])
nonce = uuid.uuid4().hex
state = 'synthetic_auth_' + nonce
code = 'TAIGA_SYNTHETIC_CODE'
callback = 'https://oauth.yandex.ru/verification_code?' + urlencode({'state': state, 'code': code})
authorize = 'https://oauth.yandex.ru/authorize?' + urlencode({'state':state,'client_id':'1666fbe22f3749c581002a4f97b2592d','redirect_uri':'https://oauth.yandex.ru/verification_code','response_type':'code','code_challenge_method':'S256','code_challenge':'a'*43})


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        body = b'<!doctype html><title>TAIGA private auth fixture</title><p>Owned synthetic parent.</p>'
        self.send_response(200); self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)


server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
parent = popup = context = None
report = {'scope': 'Synthetic private callback delivery and ownership; no real login/token exchange or account read', 'cases': {}}


def cdp(tab, method, params=None):
    return c('cdp', {'tab': tab, 'method': method, 'params': params or {}})


def isolated(body): return evaluate_isolated(c, parent, context, body)


try:
    parent = c('open', {'url': f'http://127.0.0.1:{server.server_port}/auth-fixture.mp4.html'})['id']
    for _ in range(100):
        if c('evaluate', {'tab': parent, 'expression': 'document.title==="TAIGA private auth fixture"'}): break
        time.sleep(.05)
    else: raise TimeoutError('Owned auth parent did not load')
    context = extension_context(c, parent, 'eeeepcodjkbicnbekfopineikgggcglh')
    c('evaluate', {'tab': parent, 'expression': "globalThis.taigaPublicAuthMessages=0;addEventListener('message',e=>{if(e.data?.source==='vot-auth')taigaPublicAuthMessages++});true"})
    registered = isolated('''globalThis.taigaAuthProbeReceived=false;globalThis.taigaAuthProbeListener=(message,sender,respond)=>{if(sender.id===chrome.runtime.id&&message?.type==='TAIGA_VOT_AUTH_DELIVER'&&message.data?.state===STATE&&message.data?.code===CODE){taigaAuthProbeReceived=true;respond({ok:true})}};chrome.runtime.onMessage.addListener(taigaAuthProbeListener);return (await chrome.runtime.sendMessage({type:'TAIGA_VOT_AUTH_REGISTER',state:STATE}))?.ok===true;'''.replace('STATE', json.dumps(state)).replace('CODE', json.dumps(code)))
    assert registered is True
    before = {t['id'] for t in c('tabs', {})}
    opened = isolated("return (await chrome.runtime.sendMessage({type:'TAIGA_VOT_AUTH_OPEN',state:" + json.dumps(state) + "}))?.ok===true;")
    assert opened is True
    for _ in range(100):
        new = [t for t in c('tabs', {}) if t['id'] not in before]
        if len(new) == 1: popup = new[0]['id']; break
        time.sleep(.05)
    if not popup: raise TimeoutError('Owned auth popup was not adopted')
    c('events', {'tab': popup, 'start': True, 'clear': True})
    cdp(popup, 'Fetch.enable', {'patterns': [{'urlPattern': 'https://oauth.yandex.ru/verification_code*', 'resourceType': 'Document', 'requestStage': 'Request'}, {'urlPattern':'https://oauth.yandex.ru/authorize*','resourceType':'Document','requestStage':'Request'}]})
    navigation = {}
    def navigate():
        try: navigation['result'] = isolated("return (await chrome.runtime.sendMessage({type:'TAIGA_VOT_AUTH_NAVIGATE',state:"+json.dumps(state)+",url:"+json.dumps(authorize)+"}))?.ok===true;")
        except RuntimeError: navigation['closedOrFailed'] = True
    navigator = threading.Thread(target=navigate, daemon=True)
    navigator.start()
    authorize_request = None
    for _ in range(100):
        paused = [e['params'] for e in c('events', {'tab': popup}) if e['method'] == 'Fetch.requestPaused' and e.get('params', {}).get('request', {}).get('url') == authorize]
        if paused: authorize_request = paused[-1]['requestId']; break
        time.sleep(.05)
    if not authorize_request: raise TimeoutError('Private runtime authorize navigation did not reach its reserved tab')
    cdp(popup, 'Fetch.fulfillRequest', {'requestId':authorize_request,'responseCode':302,'responseHeaders':[{'name':'Location','value':callback},{'name':'Cache-Control','value':'no-store'}]})
    report['cases']['authorizeNavigationInterceptedLocally'] = True
    request = None
    for _ in range(100):
        paused = [e['params'] for e in c('events', {'tab': popup}) if e['method'] == 'Fetch.requestPaused' and e.get('params', {}).get('request', {}).get('url') == callback]
        if paused: request = paused[-1]['requestId']; break
        time.sleep(.05)
    if not request: raise TimeoutError('Exact owned synthetic callback was not intercepted')
    body = b'<!doctype html><title>TAIGA synthetic OAuth callback</title><p>No real account or code.</p>'
    cdp(popup, 'Fetch.fulfillRequest', {'requestId': request, 'responseCode': 200, 'responseHeaders': [{'name': 'Content-Type', 'value': 'text/html; charset=utf-8'}, {'name': 'Cache-Control', 'value': 'no-store'}], 'body': base64.b64encode(body).decode()})
    navigator.join(timeout=5)
    report['cases']['privateAuthorizeNavigationAcknowledged'] = navigation.get('result') is True
    delivered = False
    for _ in range(120):
        delivered = isolated('return globalThis.taigaAuthProbeReceived===true;') is True
        if delivered: break
        time.sleep(.05)
    report['cases']['validCallbackDeliveredPrivately'] = delivered
    report['cases']['noPublicAuthMessage'] = c('evaluate', {'tab': parent, 'expression': 'taigaPublicAuthMessages===0'}) is True
    report['cases']['noPKCEInPageStorage'] = c('evaluate', {'tab': parent, 'expression': "sessionStorage.getItem('votYandexCodeVerifier')===null&&sessionStorage.getItem('votYandexState')===null"}) is True
    for _ in range(60):
        if not any(t['id'] == popup for t in c('tabs', {})): break
        time.sleep(.05)
    report['cases']['callbackPopupClosedItself'] = not any(t['id'] == popup for t in c('tabs', {}))
    report['cases']['callbackHTMLInterceptedLocally'] = True
finally:
    if parent and context:
        try:
            isolated('chrome.runtime.onMessage.removeListener(globalThis.taigaAuthProbeListener);delete globalThis.taigaAuthProbeListener;delete globalThis.taigaAuthProbeReceived;return chrome.runtime.sendMessage({type:"TAIGA_VOT_AUTH_CANCEL",state:' + json.dumps(state) + '}).then(()=>true);')
            report['syntheticOwnerCleanupAttempted'] = True
        except RuntimeError: report['syntheticOwnerCleanupAttempted'] = False
    current = {t['id'] for t in c('tabs', {})}
    for tab in [popup, parent]:
        if tab and tab in current:
            try: c('events', {'tab': tab, 'stop': True, 'clear': True})
            except RuntimeError: pass
            c('close', {'tab': tab})
    for _ in range(100):
        if not any(t['id'] in {parent, popup} for t in c('tabs', {})): break
        time.sleep(.05)
    c('activate', {'tab': selected})
    after = c('tabs', {})
    report['originalIDsURLsOrderPreserved'] = [(t['id'], t['url']) for t in after] == [(t['id'], t['url']) for t in baseline['tabs']]
    report['selectionRestored'] = next(t['id'] for t in after if t['active']) == selected
    report['settingsPreserved'] = c('settings', {}) == baseline['settings']
    report['extensionsPreserved'] = c('extensions', {}) == baseline['extensions']
    server.shutdown(); server.server_close()
    args.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))
assert report['cases'] and all(report['cases'].values()), 'Native private OAuth relay regression'
assert all(report[k] for k in ['syntheticOwnerCleanupAttempted', 'originalIDsURLsOrderPreserved', 'selectionRestored', 'settingsPreserved', 'extensionsPreserved'])
