"""Session Storage must survive a clean restart before the first page script."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import sys
from threading import Thread
import time

from check_webrtc import native_test_profile, wait_for
from taiga_update import write_json
from update_platform import inspect_app, running_owner


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        body = '''<!doctype html><html lang="ru"><title>TAIGA session storage</title>
            <script>window.initialValue = sessionStorage.getItem('owned-fixture');</script>'''
        if self.path.startswith('/child'):
            body += '''<script>
              addEventListener('message',event=>{
                if(event.source!==parent || event.data.op!=='seed-owned-frame')return;
                sessionStorage.setItem('owned-fixture',event.data.value);
                parent.postMessage({op:'owned-seeded'},'*');
              });
              parent.postMessage({op:'owned-initial',value:window.initialValue},'*');
            </script>'''
        elif self.path.startswith('/frames'):
            body += '''<script>
              window.frameReady=false;
              addEventListener('message',event=>{
                if(event.source!==document.querySelector('iframe')?.contentWindow)return;
                if(event.data.op==='owned-initial'){window.frameInitial=event.data.value;window.frameReady=true;}
              });
              window.seedFrame=value=>new Promise(resolve=>{
                const listener=event=>{
                  if(event.source!==document.querySelector('iframe').contentWindow || event.data.op!=='owned-seeded')return;
                  removeEventListener('message',listener);resolve(true);
                };
                addEventListener('message',listener);
                document.querySelector('iframe').contentWindow.postMessage({op:'seed-owned-frame',value},'*');
              });
            </script><body><iframe src="http://localhost:PORT/child"></iframe>'''.replace('PORT', str(self.server.server_port))
        self.wfile.write(body.encode())

    def log_message(self, *_):
        pass


def exercise(app, report):
    all_frames = inspect_app(app).engine['features'].get('allFrameMemoryInspection', False)
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    try:
        profiles = []
        flags = ('--no-proxy-server', '--host-resolver-rules=MAP 127.0.0.1 127.0.0.1, MAP localhost 127.0.0.1, MAP * ~NOTFOUND')
        with native_test_profile(app, flags, prepare_profile=profiles.append) as (c, restart):
            assert not c('geometry', {'diagnostics':True})['modalWindowOpen'], 'Disposable launch inherited an AppKit restore dialog'
            address = f'http://127.0.0.1:{server.server_port}'
            def evaluate(tab, expression):
                return c('evaluate', {'tab':tab, 'expression':expression})

            def ready(tab):
                try:
                    wait_for(lambda:evaluate(tab, 'document.title==="TAIGA session storage"'))
                except TimeoutError as error:
                    details=evaluate(tab,'({title:document.title,url:location.href,ready:document.readyState})')
                    raise AssertionError('Owned fixture failed: '+str({'tab':row(tab),'document':details})) from error

            def open_page(path='/'):
                tab = c('open', {'url':address+path})['id']
                ready(tab)
                return tab

            def seed(tab, value):
                assert evaluate(tab, 'sessionStorage.setItem("owned-fixture",'+json.dumps(value)+');true')

            def value(tab, first_script=False):
                ready(tab)
                return evaluate(tab, 'window.initialValue' if first_script else 'sessionStorage.getItem("owned-fixture")')

            def row(tab):
                return next(r for r in c('tabs',{}) if r['id']==tab)

            def profile(name):
                c('profile', {'profile':name})
                wait_for(lambda:c('status',{})['profile']==name and c('extensions',{})['available'])

            def preference_tabs():
                path=profiles[0]/'Chromium/agent/Preferences'
                return json.loads(path.read_text()).get('taiga',{}).get('session_storage_tabs',{})

            tabs = []
            for label in ('first', 'second'):
                tab = open_page('/?tab='+label)
                tabs.append(tab)
                seed(tab,label)
            c('activate', {'tab':tabs[0]})
            restart()
            same_ids = all(any(row['id']==tab for row in c('tabs',{})) for tab in tabs)
            stored, initial = [], []
            for tab in tabs:
                wait_for(lambda:c('evaluate', {'tab':tab, 'expression':'document.title==="TAIGA session storage"'}))
                stored.append(c('evaluate', {'tab':tab, 'expression':'sessionStorage.getItem("owned-fixture")'}))
                initial.append(c('evaluate', {'tab':tab, 'expression':'window.initialValue'}))
            proof = {'build':c('status',{})['build'], 'sameTabIDs':same_ids,
                     'twoIndependentValuesRestored':stored==['first','second'],
                     'availableBeforeFirstPageScript':initial==['first','second'],
                     'keychainUIBlocked':c('geometry',{})['keychainUIBlocked'], 'personalProfileTouched':False}
            if report:
                write_json(report, proof)
            assert same_ids
            assert proof['twoIndependentValuesRestored'], 'Clean restart lost per-tab sessionStorage'
            assert proof['availableBeforeFirstPageScript'], 'Session data was restored after website scripts ran'
            print('PASS clean restart and first page script',file=sys.stderr,flush=True)
            first, second=tabs
            c('activate', {'tab':first})
            restart()
            assert not row(second)['live'], 'Background tab was eagerly loaded'
            assert value(first)=='first'
            profile('work')
            work=open_page('/?profile=work')
            assert value(work) is None
            seed(work,'work')
            profile('agent')
            assert value(first)=='first' and value(second)=='second'
            profile('work')
            assert value(work)=='work'
            profile('agent')
            assert value(second)=='second' and row(second)['live']
            proof['lazyTabsAndProfileIsolation']=True
            print('PASS lazy tabs and profile isolation',file=sys.stderr,flush=True)

            c('activate', {'tab':first})
            def trim():
                result=c('memory', {'operation':'trim','tab':second})['results'][0]['action']
                return result if result!='protected' else None
            action=wait_for(trim)
            assert action==('discarded' if all_frames else 'suspension_requested'), action
            wait_for(lambda:row(second)['discarded'] if all_frames else not row(second)['live'])
            assert value(second)=='second' and value(second,True)=='second'
            c('navigate', {'tab':second,'url':address+'/next'})
            wait_for(lambda:evaluate(second,'location.pathname==="/next" && document.readyState==="complete"'))
            c('activate', {'tab':first})
            assert wait_for(trim)=='discarded'
            assert value(second)=='second' and value(second,True)=='second'
            proof['releasedAndDiscardedTabDataRetained']=not all_frames
            proof['singleAndMultiEntryTabDataRetained']=True
            print('PASS single-entry and multi-entry memory retention',file=sys.stderr,flush=True)

            c('cdp', {'tab':first,'method':'Runtime.evaluate','params':{
                'expression':'window.open('+json.dumps(address+'/?popup=1')+',"_blank","width=440,height=500");true',
                'returnByValue':True,'userGesture':True}})
            popup=wait_for(lambda:next((r['id'] for r in c('tabs',{}) if '?popup=1' in r['url']),None))
            c('tabs',{'operation':'pin','tab':popup,'pinned':True})
            assert value(popup)=='first', 'Popup lost the native opener clone'
            seed(popup,'popup')
            assert value(first)=='first'

            frames=[]
            for label in ('frame-a','frame-b'):
                tab=open_page('/frames?tab='+label)
                wait_for(lambda:evaluate(tab,'window.frameReady'))
                assert evaluate(tab,'seedFrame('+json.dumps(label)+')')
                frames.append(tab)
            miniature=c('miniapps',{'operation':'add','title':'Owned storage fixture','url':address+'/mini'})
            mini=next(r for r in miniature['apps'] if r['url']==address+'/mini')
            c('miniapps',{'operation':'open','id':mini['id']})
            ready(mini['tab'])
            seed(mini['tab'],'mini')
            c('miniapps',{'operation':'close','id':mini['id']})
            wait_for(lambda:not next(r for r in c('miniapps',{})['apps'] if r['id']==mini['id'])['live'])
            c('miniapps',{'operation':'open','id':mini['id']})
            assert value(mini['tab'])=='mini' and value(mini['tab'],True)=='mini'

            wait_for(lambda:second in preference_tabs())
            c('close', {'tab':second})
            wait_for(lambda:all(r['id']!=second for r in c('tabs',{})))
            wait_for(lambda:second not in preference_tabs())
            fresh=open_page('/?fresh=1')
            assert value(fresh) is None
            c('activate',{'tab':first})
            restart()
            assert value(first)=='first' and value(popup)=='popup' and value(popup,True)=='popup'
            proof['popupCloneAndColdRestore']=True
            for tab,label in zip(frames,('frame-a','frame-b')):
                wait_for(lambda:evaluate(tab,'window.frameReady'))
                assert evaluate(tab,'window.frameInitial')==label
            proof['partitionedFrameIsolation']=True
            c('miniapps',{'operation':'open','id':mini['id']})
            assert value(mini['tab'])=='mini' and value(mini['tab'],True)=='mini'
            proof['miniAppCloseAndColdRestore']=True
            assert second not in preference_tabs() and all(r['id']!=second for r in c('tabs',{}))
            proof['closedTabBindingRemoved']=True
            denied=False
            try:
                c('cdp',{'tab':first,'method':'TAIGA.sessionStorageIdentity','params':{'nonce':'untrusted-control'}})
            except RuntimeError:
                denied=True
            assert denied, 'Private namespace API was exposed through public CDP'
            proof['privateProtocolDenied']=True
            print('PASS popup, partitioned frames, mini app and closed-tab binding',file=sys.stderr,flush=True)
            seed(first,'committed-crash')
            # Exercise ordinary asynchronous DOM Storage commits, then kill only
            # this disposable app owner. This does not promise immediate write
            # durability from the synchronous JavaScript setItem() API.
            time.sleep(6)
            owner=running_owner(inspect_app(app),profiles[0])
            owner.check()
            os.kill(owner.pid,signal.SIGKILL)
            restart(after_crash=True)
            assert not c('geometry', {'diagnostics':True})['modalWindowOpen'], 'Crash recovery was blocked by AppKit window restoration'
            assert value(first)=='committed-crash' and value(first,True)=='committed-crash'
            assert value(popup)=='popup'
            for tab,label in zip(frames,('frame-a','frame-b')):
                wait_for(lambda:evaluate(tab,'window.frameReady'))
                assert evaluate(tab,'window.frameInitial')==label
            proof['settledCrashRestart']=True
            proof['disposableAppKitStateIsolated']=True
            # native_test_profile rejects fatal engine logs after every normal
            # quit, before launching the next browser generation.
            proof['cleanShutdownChecked']=True
            proof['crashSettlingSeconds']=6
        if report:
            write_json(report,proof)
        print(json.dumps(proof))
    finally:
        server.shutdown()
        server.server_close()


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('application', type=Path, nargs='?')
    parser.add_argument('--app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    app = args.app or args.application
    if app is None:
        parser.error('Provide the signed Development application')
    exercise(app, args.report)
