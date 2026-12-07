"""Run migrated workers and cached imports with their script server unavailable."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.parse import parse_qs, urlsplit

from check_webrtc import native_test_profile, wait_for
from check_extension_storage_merge import package
from merge_quota_storage import merge as merge_quota
from merge_service_workers import merge
import taiga_update as update

PAGE = r'''
(async () => {
  const p=new URLSearchParams(location.search), mode=p.get('mode'),label=p.get('label');
  if (mode==='seed') {
    await navigator.serviceWorker.register('/worker.js?label='+label,{updateViaCache:'none'});
  }
  await navigator.serviceWorker.ready;
  for(let i=0;i<80 && !navigator.serviceWorker.controller;i++) await new Promise(r=>setTimeout(r,100));
  if (!navigator.serviceWorker.controller) throw new Error('ControllerUnavailable');
  const cache=await caches.open('fixture');
  if (mode==='seed') await cache.put('/cached',new Response('Cached '+label));
  const response=await cache.match('/cached');
  const value={cache:await response?.text(),worker:await (await fetch('/offline-probe')).text(),
               registrations:(await navigator.serviceWorker.getRegistrations()).length};
  if (p.has('unregister')) {
    for(const registration of await navigator.serviceWorker.getRegistrations()) await registration.unregister();
  }
  return value;
})().then(value=>window.fixtureResult={value},error=>window.fixtureResult={failed:error.name});
'''


class Fixture(BaseHTTPRequestHandler):
    scripts_available = True
    blocked_scripts = 0

    def log_message(self, *_):
        pass

    def do_GET(self):
        parsed = urlsplit(self.path)
        query = parse_qs(parsed.query)
        label = query.get('label', [''])[0]
        if parsed.path.endswith('.js') and not Fixture.scripts_available:
            Fixture.blocked_scripts += 1
            self.send_response(503)
            self.end_headers()
            self.wfile.write(b'Owned script server unavailable')
            return
        if parsed.path == '/worker.js':
            body = ("importScripts('/dependency.js?label=" + label + "');\n" +
                    "self.addEventListener('install',e=>e.waitUntil(self.skipWaiting()));\n" +
                    "self.addEventListener('activate',e=>e.waitUntil(self.clients.claim()));\n" +
                    "self.addEventListener('fetch',e=>{if(new URL(e.request.url).pathname==='/offline-probe')" +
                    "e.respondWith(new Response('Worker " + label + " '+fixtureDependency));});").encode()
            content = 'application/javascript'
        elif parsed.path == '/dependency.js':
            body = ('const fixtureDependency=' + json.dumps('Imported ' + label) + ';').encode()
            content = 'application/javascript'
        elif parsed.path == '/' and query.get('mode', [''])[0] in ('seed','read'):
            body = ('<!doctype html><html lang="ru"><meta charset="utf-8"><title>TAIGA worker fixture</title>'
                    '<body><script>' + PAGE + '</script>').encode()
            content = 'text/html; charset=utf-8'
        else:
            self.send_response(503)
            self.end_headers()
            self.wfile.write(b'Network fallback must not satisfy worker readback')
            return
        self.send_response(200)
        self.send_header('Content-Type', content)
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def exercise(app, tool, report):
    server = ThreadingHTTPServer(('127.0.0.1',0),Fixture)
    Thread(target=server.serve_forever,daemon=True).start()
    flags = ('--no-proxy-server','--host-resolver-rules=MAP *.localhost 127.0.0.1, MAP * ~NOTFOUND')
    proof = {'personalProfileTouched':False,'remoteRequests':False}
    try:
        with TemporaryDirectory(prefix='taiga-service-worker-check-') as temporary:
            root=Path(temporary).resolve()
            source=root/'source'
            current=None
            extension=root/'extension'
            extension_id=package(extension)
            manifest=json.loads((extension/'manifest.json').read_text())
            manifest['background']={'service_worker':'worker.js'}
            (extension/'manifest.json').write_text(json.dumps(manifest))

            def extension_code(generation):
                # The installed version and public key intentionally stay the
                # same. Only the target's corrected executable differs.
                (extension/'worker.js').write_text(
                    'chrome.runtime.onMessage.addListener((message,sender,reply)=>{'
                    'reply(' + json.dumps(generation) + ');});')

            def extension_probe(c, expected, install=False):
                tab=c('open',{'url':'about:blank'})['id']
                try:
                    if install:
                        result=c('cdp',{'tab':tab,'method':'Extensions.loadUnpacked',
                                        'params':{'path':str(extension)}})
                        assert result['id']==extension_id
                    c('navigate',{'tab':tab,'url':f'chrome-extension://{extension_id}/view.html'})
                    wait_for(lambda:c('evaluate',{'tab':tab,'expression':
                        'document.title'})=='TAIGA owned extension storage')
                    value=c('evaluate',{'tab':tab,'expression':
                        'chrome.runtime.sendMessage("generation")'})
                    assert value==expected, {'extensionWorker':value,'expected':expected}
                    return value
                finally:
                    c('close',{'tab':tab})

            def prepare(profile):
                nonlocal current
                current=profile

            def fixture(c,host,mode,label,unregister=False):
                url=f'http://{host}.localhost:{server.server_port}/?mode={mode}&label={label}'
                if unregister:
                    url+='&unregister=1'
                tab=c('open',{'url':url})['id']
                try:
                    response=wait_for(lambda:c('evaluate',{'tab':tab,'expression':'window.fixtureResult??null'}))
                    assert 'failed' not in response,response
                    value=response['value']
                    assert value=={'cache':'Cached '+label,'worker':'Worker '+label+' Imported '+label,'registrations':1},value
                    return value
                finally:
                    c('close',{'tab':tab})

            with native_test_profile(app,flags,prepare_profile=prepare) as (c,restart):
                # Reproduce the real snapshots' disjoint immutable resource IDs.
                # The unit suite separately proves collisions fail without output.
                for i in range(4):
                    fixture(c,'padding'+str(i),'seed','padding',True)
                incoming=fixture(c,'shared','seed','source')
                additional=fixture(c,'source','seed','source')
                extension_code('source-old-code')
                extension_probe(c,'source-old-code',install=True)

                def snapshot():
                    source.mkdir(mode=0o700)
                    for name in ('Service Worker','WebStorage'):
                        update.copy(current/'Chromium/agent'/name,source/name)
                restart(before_launch=snapshot)

            extension_code('target-corrected-code')
            with native_test_profile(app,flags,prepare_profile=prepare) as (c,restart):
                extension_probe(c,'target-corrected-code',install=True)
                independent=fixture(c,'target','seed','target')
                fixture(c,'shared','seed','old')
                def install():
                    baseline=current/'Chromium/agent'
                    quota=root/'quota'
                    proof['quota']=merge_quota(source,baseline,quota)
                    output=root/'workers'
                    proof['workers']=merge(tool,source,baseline,quota,output)
                    for name in ('Service Worker','WebStorage'):
                        (baseline/name).rename(root/('previous-'+name))
                    output.rename(baseline/'Service Worker')
                    (quota/'WebStorage').rename(baseline/'WebStorage')
                    Fixture.scripts_available=False
                restart(before_launch=install)
                assert fixture(c,'shared','read','source')==incoming
                assert fixture(c,'source','read','source')==additional
                assert fixture(c,'target','read','target')==independent
                extension_probe(c,'target-corrected-code')
                restart()
                assert fixture(c,'shared','read','source')==incoming
                assert fixture(c,'source','read','source')==additional
                assert fixture(c,'target','read','target')==independent
                extension_probe(c,'target-corrected-code')
                proof.update({'build':c('status',{})['build'],'scriptsUnavailableDuringReadback':True,
                              'sourceAndRetainedWorkersRan':True,'cachedImportsRan':True,
                              'sameVersionTargetExtensionCodePreserved':True,
                              'legacyCacheStorageReadback':True,'coldRestartReadback':True,
                              'blockedScriptRequests':Fixture.blocked_scripts,
                              'keychainUIBlocked':c('geometry',{})['keychainUIBlocked']})
    finally:
        server.shutdown()
        server.server_close()
    if report:
        update.write_json(report,proof)
    print(json.dumps(proof))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,required=True)
    parser.add_argument('--tool',type=Path,required=True)
    parser.add_argument('--report',type=Path)
    args=parser.parse_args()
    exercise(args.app,args.tool,args.report)
