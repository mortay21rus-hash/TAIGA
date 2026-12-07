"""Real slow native download progress in bytes and the actual macOS Dock badge."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event,Thread
import time
from check_webrtc import native_test_profile,wait_for

PAYLOAD=b'TAIGA owned progress fixture\n'*250000
NAME='taiga-owned-progress.bin'
class Page(BaseHTTPRequestHandler):
    def log_message(self,*_):pass
    def do_GET(self):
        if self.path!='/'+NAME:
            body=f'<!doctype html><title>Owned download</title><a href="/{NAME}" download>Download</a>'.encode()
            self.send_response(200);self.send_header('Content-Type','text/html');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body);return
        self.send_response(200);self.send_header('Content-Type','application/octet-stream');self.send_header('Content-Disposition','attachment; filename="'+NAME+'"');self.send_header('Content-Length',str(len(PAYLOAD)));self.end_headers()
        try:
            chunk=512*1024
            self.wfile.write(PAYLOAD[:chunk]);self.wfile.flush()
            self.server.release.wait(getattr(self.server,"holdTimeout",35))
            for offset in range(chunk,len(PAYLOAD),chunk):
                self.wfile.write(PAYLOAD[offset:offset+chunk]);self.wfile.flush();time.sleep(.1)
        except (BrokenPipeError,ConnectionResetError):pass

def check(c,server,directory):
    tab=c('open',{'url':f'http://127.0.0.1:{server.server_port}/'})['id']
    wait_for(lambda:c('evaluate',{'tab':tab,'expression':'document.readyState==="complete" && !!document.querySelector("a")'}))
    context=c('cdp',{'tab':tab,'method':'Target.getTargetInfo'})['targetInfo']['browserContextId']
    c('cdp',{'tab':tab,'method':'Browser.setDownloadBehavior','params':{'behavior':'allow','browserContextId':context,'downloadPath':str(directory)}})
    def current():return next((x for x in c('downloads',{}) if x['name']==NAME),None)
    def badge():return c('geometry',{'diagnostics':True})['downloadDockBadge']
    try:
        c('evaluate',{'tab':tab,'expression':'document.querySelector("a").click();true'})
        first=wait_for(lambda:(x:=current()) if (x:=current()) and 0<x['percent']<100 and x.get('receivedBytes',0)>0 else None)
        expected=str(int(100*first['receivedBytes']/first['totalBytes']))+'%'
        assert wait_for(lambda:badge()==expected), (badge(),first)
        server.release.set()
        done=wait_for(lambda:(x:=current()) if (x:=current()) and x['complete'] else None)
        wait_for(lambda:badge()=='')
        path=Path(done['path']);assert path.parent.resolve()==directory.resolve()
        assert sha256(path.read_bytes()).digest()==sha256(PAYLOAD).digest()
        return {'complete':True,'nativeBytes':True,'actualDockBadge':expected,'badgeClearedOnFinish':True,'downloadSHA256Matches':True}
    finally:
        server.release.set()
        c('cdp',{'tab':tab,'method':'Browser.setDownloadBehavior','params':{'behavior':'default','browserContextId':context}})
        c('close',{'tab':tab})

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--report',type=Path,required=True);args=p.parse_args()
    with TemporaryDirectory(prefix='taiga-progress-fixture-') as tmp:
        with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
            server.release=Event();Thread(target=server.serve_forever,daemon=True).start()
            try:
                with native_test_profile(args.app,foreground=True) as (c,_):proof=check(c,server,Path(tmp))
            finally:server.release.set();server.shutdown()
    proof['cleanNativeExit']=True;args.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
