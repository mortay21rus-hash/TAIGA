"""Browser-owned text tools must not pin idle documents in RAM."""
import argparse,json,time
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
from threading import Thread,Lock
from urllib.parse import urlsplit,parse_qs
from check_webrtc import native_test_profile,wait_for

class Page(BaseHTTPRequestHandler):
    def log_message(self,*_):pass
    def do_GET(self):
        parts=urlsplit(self.path)
        if parts.path=='/tick':
            key=parse_qs(parts.query).get('from',[''])[0]
            with self.server.tick_lock:self.server.ticks[key]=self.server.ticks.get(key,0)+1
            self.send_response(204);self.end_headers();return
        body='''<!doctype html><meta charset="utf-8"><title>Owned memory acceptance</title>
        <textarea id="draft">Обычный текст</textarea><p>Статичная собственная страница.</p>
        <script>window.stamp=crypto.randomUUID();setInterval(()=>fetch('/tick?from='+encodeURIComponent(location.pathname)),100);</script>'''
        if self.path=='/forged':
            body+='''<script>const h=document.createElement('taiga-text-tools');h.id='siteOwned';document.body.append(h);const input=document.createElement('textarea');h.attachShadow({mode:'closed'}).append(input);input.value='own site draft';window.authorField=input;</script>'''
        data=body.encode();self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8');self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)

def check(c,port,server):
    control=c('open',{'url':f'http://127.0.0.1:{port}/control'})['id']
    report={'complete':False,'build':c('status',{})['build'],'cases':[],'onlyOwnedPages':True}
    try:
        for name in ['closed','editor-open','forged','author-light-dom','reopened']:
            tab=c('open',{'url':f'http://127.0.0.1:{port}/'+name})['id']
            ev=lambda s:c('evaluate',{'tab':tab,'expression':s})
            try:
                wait_for(lambda:ev('document.readyState==="complete"&&!!document.querySelector("#draft")'))
                c('activate',{'tab':tab});ev('draft.focus();draft.select();true')
                assert c('text_edit',{'operation':'capture','tab':tab})['open']
                if name=='author-light-dom':
                    ev("(()=>{const h=document.querySelector('taiga-text-tools');window.authorField=document.createElement('textarea');authorField.value='own light draft';h.append(authorField);return true})()")
                if name!='editor-open':
                    c('text_edit',{'operation':'close'});ev('draft.blur();getSelection().removeAllRanges();true')
                    if name=='reopened':
                        ev('draft.focus();draft.select();true');assert c('text_edit',{'operation':'capture','tab':tab})['open']
                        c('text_edit',{'operation':'close'});ev('draft.blur();getSelection().removeAllRanges();true')
                # The owned UI dismisses asynchronously through its isolated world.
                time.sleep(.2)
                c('activate',{'tab':control})
                result=c('memory',{'operation':'trim','tab':tab})['results'][0]['action']
                expected='protected' if name in ['editor-open','forged','author-light-dom'] else 'discarded'
                assert result==expected,f'{name}: expected {expected}, got {result}'
                if name in ['forged','author-light-dom']:
                    assert ev("authorField.isConnected && authorField.value.startsWith('own ')")
                if result=='discarded':
                    # Observe the hidden page out-of-band: querying its DOM via
                    # MCP would intentionally wake it and invalidate this check.
                    time.sleep(.3)
                    with server.tick_lock:before=server.ticks.get('/'+name,0)
                    time.sleep(2.2)
                    with server.tick_lock:after=server.ticks.get('/'+name,0)
                    assert before>0, 'The heartbeat fixture never started'
                    assert after==before, 'Browser UI restarted background work after discard'
                    c('activate',{'tab':tab});wait_for(lambda:ev('document.readyState==="complete"'))
                    assert ev('document.wasDiscarded')
                report['cases'].append({'case':name,'action':result,'passed':True})
            finally:
                c('text_edit',{'operation':'close'});c('close',{'tab':tab})
        report['noBackgroundWakeAfterDiscard']=True;report['complete']=True;return report
    finally:c('close',{'tab':control})

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--report',type=Path,required=True);a=p.parse_args()
    with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
        server.ticks={};server.tick_lock=Lock()
        Thread(target=server.serve_forever,daemon=True).start()
        try:
            with native_test_profile(a.app,foreground=True) as (c,_):proof=check(c,server.server_port,server)
        finally:server.shutdown()
    proof['cleanNativeExit']=True;a.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
