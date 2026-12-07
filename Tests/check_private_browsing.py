"""Native incognito isolation, storage, close and crash cleanup; authored localhost only."""
import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from check_webrtc import native_test_profile, wait_for

class Page(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        body = b'<!doctype html><title>Owned private page</title><p>Storage isolation</p>'
        self.send_response(200); self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

def check(c, port):
    url = f'http://127.0.0.1:{port}/'
    regular = c('open', {'url': url})['id']
    wait_for(lambda: c('evaluate', {'tab':regular, 'expression':'document.readyState==="complete" && document.title==="Owned private page"'}))
    c('evaluate', {'tab':regular, 'expression':'localStorage.setItem("owned","regular");document.cookie="owned=regular;path=/";true'})
    item = c('private_windows', {'operation':'open'})
    identifier = item['id']; directory = Path(item['directory'])
    def pc(action, **params):
        return c('private_windows', {'operation':'command', 'id':identifier, 'command':{'action':action, **params}})
    try:
        status = pc('status')
        assert status['private'] is True
        # A loopback peer cannot redirect the controller (and its bearer) to a
        # second server. This modifies only this owned child's temporary IPC file.
        control_file=directory/'control.json';original_control=control_file.read_bytes();redirected=[]
        class Receiver(BaseHTTPRequestHandler):
            def log_message(self,*_):pass
            def do_POST(self):
                redirected.append(self.headers.get('Authorization'));self.send_response(200);self.end_headers();self.wfile.write(b'{"result":true}')
        with ThreadingHTTPServer(('127.0.0.1',0),Receiver) as receiver:
            Thread(target=receiver.serve_forever,daemon=True).start()
            class Redirect(BaseHTTPRequestHandler):
                def log_message(self,*_):pass
                def do_POST(self):
                    self.send_response(307);self.send_header('Location',f'http://127.0.0.1:{receiver.server_port}/must-not-follow');self.end_headers()
            with ThreadingHTTPServer(('127.0.0.1',0),Redirect) as redirect:
                Thread(target=redirect.serve_forever,daemon=True).start()
                try:
                    original=json.loads(original_control);original.update(port=str(redirect.server_port),token='owned-redirect-fixture')
                    control_file.write_text(json.dumps(original))
                    try:pc('status')
                    except RuntimeError:pass
                    else:raise AssertionError('Private controller followed an IPC redirect')
                    assert not redirected,'Private bearer sent to a redirect target'
                finally:control_file.write_bytes(original_control);redirect.shutdown();receiver.shutdown()
        tab = pc('open', url=url)['id']
        wait_for(lambda: pc('evaluate', tab=tab, expression='document.readyState==="complete" && document.title==="Owned private page"'))
        assert pc('status')['privateContext'] is True, 'Native CEF context has a disk cache path'
        assert pc('evaluate', tab=tab, expression='localStorage.getItem("owned")') is None
        assert pc('evaluate', tab=tab, expression='document.cookie') == ''
        pc('evaluate', tab=tab, expression='localStorage.setItem("owned","private");document.cookie="owned=private;path=/";true')
        assert c('evaluate', {'tab':regular,'expression':'localStorage.getItem("owned")'}) == 'regular'
        assert 'owned=regular' in c('evaluate', {'tab':regular,'expression':'document.cookie'})
        assert not list(directory.glob('session*.json')), 'Private tabs persisted to a session file'
        assert not list(directory.glob('closed-tabs*.json'))
        c('private_windows', {'operation':'close', 'id':identifier})
        wait_for(lambda: not directory.exists())
        identifier = ''
        again = c('private_windows', {'operation':'open'})
        identifier = again['id']; directory = Path(again['directory'])
        tab = pc('open', url=url)['id']
        wait_for(lambda: pc('evaluate', tab=tab, expression='document.readyState==="complete" && document.title==="Owned private page"'))
        assert pc('evaluate', tab=tab, expression='localStorage.getItem("owned")') is None
        assert pc('evaluate', tab=tab, expression='document.cookie') == ''
        import os,signal
        # Kill only this registered, disposable child; the ordinary QA process
        # remains alive and is responsible for cleaning the crashed private root.
        os.kill(again['pid'],signal.SIGKILL)
        wait_for(lambda: not directory.exists()); identifier = ''
        assert c('evaluate',{'tab':regular,'expression':'localStorage.getItem("owned")'})=='regular'
        return {'complete':True,'nativeOffTheRecord':True,'IPCRejectsRedirects':True,'cookiesAndLocalStorageIsolated':True,
                'freshPrivateSession':True,'rootsRemovedAfterClose':True,'crashRootRemoved':True,'onlyOwnedPages':True}
    finally:
        if identifier:
            c('private_windows', {'operation':'close', 'id':identifier})
            wait_for(lambda: not directory.exists())
        c('close', {'tab':regular})

if __name__ == '__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True)
    p.add_argument('--report',type=Path,required=True);args=p.parse_args()
    with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
        Thread(target=server.serve_forever,daemon=True).start()
        try:
            with native_test_profile(args.app,foreground=True) as (c,_): proof=check(c,server.server_port)
        finally: server.shutdown()
    proof['cleanNativeExit']=True;args.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
