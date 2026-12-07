"""Adversarial VOT boundary check: Development Agent, owned loopback data only."""
import argparse
import importlib.util
import json
import os
import pathlib
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from vot_native_context import extension_context, evaluate_isolated

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--report', type=pathlib.Path, required=True)
parser.add_argument('--main-agent', action='store_true', help='Use only the agent profile of the already-running main app')
args = parser.parse_args()
source = pathlib.Path(__file__).resolve().parents[1]
expected = pathlib.Path.home() / ('Library/Application Support/TAIGA/control.json' if args.main_agent else 'Library/Application Support/TAIGA Development/control.json')
control = pathlib.Path(os.environ.get('TAIGA_CONTROL_FILE', expected)).resolve()
if control != expected.resolve():
    raise SystemExit('Only the explicitly selected TAIGA control file is permitted')
os.environ['TAIGA_CONTROL_FILE'] = str(control)
spec = importlib.util.spec_from_file_location('taiga_mcp', source / 'Scripts/taiga_mcp.py')
client = importlib.util.module_from_spec(spec)
spec.loader.exec_module(client)
c = client.command
assert c('status', {})['profile'] == 'agent'
baseline = {key: c(key, {}) for key in ['tabs', 'settings', 'extensions']}
original = next(tab['id'] for tab in baseline['tabs'] if tab['active'])
extension = 'eeeepcodjkbicnbekfopineikgggcglh'
nonce = uuid.uuid4().hex
key, value = 'taigaSyntheticBoundary_' + nonce, 'not-a-credential-' + nonce
hits = {'untrusted': 0, 'trusted': 0}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path.startswith('/untrusted-' + nonce): hits['untrusted'] += 1
        if self.path.startswith('/trusted-' + nonce): hits['trusted'] += 1
        body = b'''<!doctype html><title>TAIGA isolated VOT boundary</title>
<div id="movie_player"></div><video id="fixture_html5_api" class="vjs-tech"></video>
<script>
window.ytcfg={data_:{INNERTUBE_CLIENT_VERSION:'owned-fixture'}};
window.ytInitialPlayerResponse={videoDetails:{videoId:'owned-fixture',title:'Synthetic media',lengthSeconds:'151'}};
const p=document.querySelector('#movie_player');p.getVideoData=()=>({video_id:'owned-fixture'});p.getVolume=()=>42;
window.videojs={getPlayer:()=>({id:()=> 'fixture',duration:()=>151,currentSources:()=>[{src:'https://owned.invalid/media.mp4'}],options_:{courseId:'owned-course'}})};
window.Videoview={getPlayerObject:()=>({vars:{duration:151,md_title:'Owned VK metadata'}})};
window.playerConfig={video:{duration:151,title:'Owned Vimeo metadata'},request:{files:{},text_tracks:[]}};
window.jwplayer=()=>({getPlaylistItem:()=>({file:'https://owned.invalid/jw.mp4'}),getDuration:()=>151});
window.appMediaViewer={live:false,target:{message:{peer_id:{_:'peerChannel'},media:{_:'messageMediaDocument',document:{type:'video'}},mid:42,peerId:7}},managers:{appPeersManager:{getPeerUsername:async()=> 'owned-channel'}}};
document.querySelector('video').plyr={media:true,duration:151,source:'https://owned.invalid/plyr.mp4',config:{tracks:[]}};
</script><p>Owned synthetic fixture. No account data.</p>'''
        if self.path.startswith(('/trusted-', '/untrusted-')): body = b'synthetic-xhr-positive-control'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html' if self.path.startswith('/fixture') else 'text/plain')
        self.send_header('Access-Control-Allow-Origin', 'chrome-extension://eeeepcodjkbicnbekfopineikgggcglh')
        self.send_header('Access-Control-Allow-Credentials', 'true')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f'http://127.0.0.1:{server.server_port}/fixture.mp4.html'
other_origin = f'http://localhost:{server.server_port}'
owned = session = context_id = None
report = {'scope': 'Isolated Agent synthetic storage/media/XHR; no real account keys requested', 'cases': {}}


def cdp(method, params=None, worker=False):
    fields = {'tab': owned, 'method': method, 'params': params or {}}
    if worker: fields['sessionId'] = session
    return c('cdp', fields)


def worker(expression):
    result = cdp('Runtime.evaluate', {'expression': expression, 'awaitPromise': True, 'returnByValue': True}, True)
    if result.get('exceptionDetails'): raise RuntimeError('Synthetic extension operation failed')
    return result.get('result', {}).get('value')


def isolated(body):
    return evaluate_isolated(c, owned, context_id, body)


try:
    owned = c('open', {'url': url})['id']
    for _ in range(100):
        if c('evaluate', {'tab': owned, 'expression': 'document.title==="TAIGA isolated VOT boundary"'}): break
        time.sleep(.05)
    else: raise TimeoutError('Fixture not loaded')
    context = cdp('Target.getTargetInfo')['targetInfo'].get('browserContextId')
    assert context
    targets = cdp('Target.getTargets')['targetInfos']
    workers = [t for t in targets if t['type'] == 'service_worker' and t.get('browserContextId') == context and t['url'].startswith(f'chrome-extension://{extension}/')]
    assert len(workers) == 1, 'Exactly one same-context VOT worker required'
    session = cdp('Target.attachToTarget', {'targetId': workers[0]['targetId'], 'flatten': True})['sessionId']
    context_id = extension_context(c, owned, extension)
    assert worker('chrome.storage.local.set(' + json.dumps({key: value}) + ').then(()=>true)')
    report['cases']['mainWorldHasNoPrivilegedGlobals'] = c('evaluate', {'tab': owned, 'expression': '''typeof GM_getValue==='undefined'&&typeof GM_xmlhttpRequest==='undefined'&&typeof GM==='undefined'&&!globalThis[Symbol.for('taiga.vot.privateBridge')]&&typeof document.querySelector('#movie_player').getPlayerResponse==='undefined' '''})
    attack = '''new Promise(resolve=>{let replies=0;const receive=e=>{if(e.data?.__VOT_EXT_BRIDGE__)replies++};window.addEventListener('message',receive);
const send=(action,payload)=>window.postMessage({__VOT_EXT_BRIDGE__:true,type:'VOT_EXT_REQ',id:crypto.randomUUID(),action,payload},location.origin);
send('handshake',{});send('gm_getValue',{key:KEY});send('gm_setValue',{key:KEY,value:'page-overwrite'});send('gm_deleteValue',{key:KEY});
window.postMessage({__VOT_EXT_BRIDGE__:true,type:'VOT_EXT_XHR_START',requestId:crypto.randomUUID(),details:{method:'GET',url:URL,responseType:'text'}},location.origin);
setTimeout(()=>{window.removeEventListener('message',receive);resolve(replies)},1000)})'''.replace('KEY', json.dumps(key)).replace('URL', json.dumps(other_origin + '/untrusted-' + nonce))
    # Count only extension response types, not the attacker's own request events.
    attack = attack.replace("if(e.data?.__VOT_EXT_BRIDGE__)replies++", "if(['VOT_EXT_RES','VOT_EXT_XHR_ACK','VOT_EXT_XHR_EVENT','VOT_EXT_BRIDGE_READY'].includes(e.data?.type))replies++")
    report['cases']['publicRequestsReceiveNoPrivilegedReplies'] = c('evaluate', {'tab': owned, 'expression': attack}) == 0
    report['cases']['pageCannotWriteOrDeleteStorage'] = worker('chrome.storage.local.get(' + json.dumps(key) + ').then(x=>x[' + json.dumps(key) + ']===' + json.dumps(value) + ')') is True
    report['cases']['pageCannotUsePrivilegedXHR'] = hits['untrusted'] == 0
    report['cases']['trustedPrivateStorageWorks'] = isolated('return typeof GM!=="undefined" && typeof GM.getValue==="function" && await GM.getValue(' + json.dumps(key) + ')===' + json.dumps(value) + ';') is True
    media = isolated('''const y=document.querySelector('#movie_player');const v=videojs.getPlayer('fixture');const j=jwplayer();return {
      config:ytcfg.data_.INNERTUBE_CLIENT_VERSION==='owned-fixture',youtube:y.getVideoData().video_id==='owned-fixture'&&y.getVolume()===42,
      videojs:v?.duration()===151&&v.options_.courseId==='owned-course',jwplayer:j?.getPlaylistItem().file.endsWith('/jw.mp4'),
      vimeo:playerConfig.video.duration===151,vk:Videoview.getPlayerObject()?.vars.md_title==='Owned VK metadata',
      plyr:document.querySelector('video').plyr?.source.endsWith('/plyr.mp4'),telegram:await appMediaViewer.managers.appPeersManager.getPeerUsername(7)==='owned-channel'};''')
    report['media'] = media
    report['cases']['reviewedMediaFacadesWork'] = isinstance(media, dict) and all(media.values())
    xhr = isolated('return await new Promise(resolve=>{GM_xmlhttpRequest({method:"GET",url:' + json.dumps(other_origin + '/trusted-' + nonce) + ',responseType:"text",timeout:5000,onload:r=>resolve(r.status===200&&r.responseText==="synthetic-xhr-positive-control"),onerror:()=>resolve(false),ontimeout:()=>resolve(false)})});')
    report['cases']['trustedPrivateXHRWorks'] = xhr is True and hits['trusted'] == 1
    # Public lifecycle spoofing cannot retire the private bridge.
    c('evaluate', {'tab': owned, 'expression': 'document.dispatchEvent(new CustomEvent("vot-ext:bridge-takeover",{detail:"page-forgery"}));true'})
    report['cases']['publicTakeoverCannotRetireBridge'] = isolated('return await GM.getValue(' + json.dumps(key) + ')===' + json.dumps(value) + ';') is True
    auth_state = 'synthetic_auth_' + nonce
    auth = isolated('''const state=STATE;const registered=await chrome.runtime.sendMessage({type:'TAIGA_VOT_AUTH_REGISTER',state});const refused=await chrome.runtime.sendMessage({type:'TAIGA_VOT_AUTH_CALLBACK',state,code:'synthetic-code'});const cancelled=await chrome.runtime.sendMessage({type:'TAIGA_VOT_AUTH_CANCEL',state});return registered?.ok===true&&refused?.ok===false&&cancelled?.ok===true;'''.replace('STATE', json.dumps(auth_state)))
    report['cases']['runtimeRejectsCallbackFromWrongWebsite'] = auth is True
    # Repeated delivery into a live extension world must remain idempotent.
    # Re-evaluate the exact trusted compiled isolated scripts in that world;
    # the local fixture deliberately has no optional scripting host grant.
    package = source / 'Resources/VOT/content-scripts'
    for name in ['bridge.js', 'prelude.js', 'content.js']:
        response = cdp('Runtime.evaluate', {'contextId': context_id, 'expression': (package / name).read_text(), 'awaitPromise': True, 'returnByValue': True})
        if response.get('exceptionDetails'): raise RuntimeError('Trusted same-world reinjection failed')
    reinjected = True
    report['cases']['sameWorldReinjectionPreservesPrivateStorage'] = reinjected is True and isolated('return await GM.getValue(' + json.dumps(key) + ')===' + json.dumps(value) + ';') is True
    manifest = worker('Promise.resolve(chrome.runtime.getManifest()).then(m=>m.content_scripts.map(s=>({world:s.world,js:s.js})))')
    report['cases']['onlyMediaAdapterRunsInMain'] = all(entry['world'] == 'ISOLATED' or entry['js'] == ['content-scripts/page-media.js'] for entry in manifest)
finally:
    if session:
        try:
            report['syntheticMarkerRemoved'] = worker('chrome.storage.local.remove(' + json.dumps(key) + ').then(()=>chrome.storage.local.get(' + json.dumps(key) + ')).then(x=>!Object.hasOwn(x,' + json.dumps(key) + '))') is True
        finally: cdp('Target.detachFromTarget', {'sessionId': session})
    if owned:
        try: c('events', {'tab': owned, 'stop': True, 'clear': True})
        except RuntimeError: pass
        c('close', {'tab': owned})
        for _ in range(100):
            if not any(tab['id'] == owned for tab in c('tabs', {})): break
            time.sleep(.05)
    c('activate', {'tab': original})
    after = c('tabs', {})
    report['originalIDsURLsOrderPreserved'] = [(t['id'], t['url']) for t in after] == [(t['id'], t['url']) for t in baseline['tabs']]
    report['selectionRestored'] = next(t['id'] for t in after if t['active']) == original
    report['settingsPreserved'] = c('settings', {}) == baseline['settings']
    report['extensionsPreserved'] = c('extensions', {}) == baseline['extensions']
    server.shutdown(); server.server_close()
    args.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))
assert report['cases'] and all(report['cases'].values()), 'VOT native boundary or functional regression'
assert all(report.get(key) for key in ['syntheticMarkerRemoved', 'originalIDsURLsOrderPreserved', 'selectionRestored', 'settingsPreserved', 'extensionsPreserved'])
