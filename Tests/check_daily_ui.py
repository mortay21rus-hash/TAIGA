"""Own visible UI fixture for physical Enter and native editor/download inspection."""
import argparse
from pathlib import Path
import json
import time
from tempfile import TemporaryDirectory
from threading import Thread,Event
from http.server import ThreadingHTTPServer
from check_download_progress import Page,NAME
from check_webrtc import native_test_profile,wait_for

p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--state',type=Path,required=True);args=p.parse_args()
def stage(name,c,tab,**extra):
    args.state.write_text(json.dumps({'stage':name,'tab':tab,**extra}))
    proceed=args.state.with_suffix('.continue')
    deadline=time.monotonic()+180
    while not proceed.exists() and time.monotonic()<deadline:time.sleep(.1)
    if not proceed.exists():raise TimeoutError('Visible QA handoff expired')
    proceed.unlink()

with TemporaryDirectory(prefix='taiga-visible-qa-') as tmp:
    with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
        server.release=Event();server.holdTimeout=180;Thread(target=server.serve_forever,daemon=True).start()
        try:
            with native_test_profile(args.app,foreground=True) as (c,_):
                tab=c('open',{'url':f'http://127.0.0.1:{server.server_port}/'})['id']
                wait_for(lambda:c('evaluate',{'tab':tab,'expression':'document.readyState==="complete"&&!!document.querySelector("a")'}))
                context=c('cdp',{'tab':tab,'method':'Target.getTargetInfo'})['targetInfo']['browserContextId']
                c('cdp',{'tab':tab,'method':'Browser.setDownloadBehavior','params':{'behavior':'allow','browserContextId':context,'downloadPath':tmp}})
                c('evaluate',{'tab':tab,'expression':'document.querySelector("a").click();true'})
                wait_for(lambda:any(x['name']==NAME and 0<x['percent']<100 for x in c('downloads',{})))
                # An additional owned textarea is visible only on the local fixture.
                c('evaluate',{'tab':tab,'expression':'const t=document.createElement("textarea");t.id="ownedDraft";t.value="Текст для проверки орфографии и стиля";t.style="margin:40px;width:500px;height:160px";document.body.append(t);t.focus();t.select();true'})
                stage('download',c,tab)
                server.release.set();wait_for(lambda:any(x['name']==NAME and x['complete'] for x in c('downloads',{})))
                c('evaluate',{'tab':tab,'expression':'ownedDraft.focus();ownedDraft.select();true'})
                c('text_edit',{'operation':'capture','tab':tab})
                stage('editor',c,tab)
                c('text_edit',{'operation':'close'})
                c('close',{'tab':tab})
        finally:server.release.set();server.shutdown()
args.state.write_text(json.dumps({'stage':'complete','cleanNativeExit':True}))
