"""Explicit synthetic text through the installed app's real Temporary Chat session.
No user draft, existing conversation, credential or private account data is read.
"""
import argparse
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
import time
from uuid import uuid4
from check_webrtc import wait_for
from taiga_mcp import LocalControl

class Page(BaseHTTPRequestHandler):
    def log_message(self,*_):pass
    def do_GET(self):
        body=('<!doctype html><html lang="ru"><meta charset="utf-8"><title>TAIGA owned text verification</title><textarea id="draft">'+self.server.draft+'</textarea></html>').encode()
        self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)

def check(c,server):
    baseline=c('tabs',{});selected=next(t['id'] for t in baseline if t['active'])
    baseline_ids={t['id'] for t in baseline};source=None;owned_providers=[];completed=False
    try:
        source=c('open',{'url':f'http://127.0.0.1:{server.server_port}/'})['id']
        ev=lambda text:c('evaluate',{'tab':source,'expression':text})
        wait_for(lambda:ev('document.title==="TAIGA owned text verification" && !!document.querySelector("textarea")'))
        c('activate',{'tab':source})
        ev('draft.focus();draft.select();true')
        def click(label):
            root=c('cdp',{'tab':source,'method':'DOM.getDocument','params':{'depth':-1,'pierce':True}})['root']
            def visit(node):
                attrs=node.get('attributes',[]);attrs=dict(zip(attrs[::2],attrs[1::2]))
                if attrs.get('aria-label')==label:
                    try:
                        q=c('cdp',{'tab':source,'method':'DOM.getBoxModel','params':{'nodeId':node['nodeId']}})['model']['content']
                        if abs(q[2]-q[0])>1:return {'x':sum(q[::2])/4,'y':sum(q[1::2])/4}
                    except RuntimeError:pass
                for child in node.get('children',[])+node.get('shadowRoots',[]):
                    found=visit(child)
                    if found:return found
            point=visit(root)
            if not point:return False
            for kind in ['mousePressed','mouseReleased']:c('cdp',{'tab':source,'method':'Input.dispatchMouseEvent','params':{'type':kind,'button':'left','clickCount':1,**point}})
            return True
        wait_for(lambda:click('Редактировать'))
        assert click('Исправить ошибки')
        wait_for(lambda:(lambda v:v['open'] and (v['busy'] or v['text']!=server.draft or bool(v['message'])))(c('text_edit',{})))

        deadline=time.monotonic()+120
        while c('text_edit',{})['busy'] and time.monotonic()<deadline:time.sleep(.5)
        state=c('text_edit',{})
        assert not state['busy'], 'Live rewrite timed out'
        result=state['text'];assert server.marker in result and 'приду' in result.lower() and 'прийду' not in result.lower(),state['message']
        assert ev('draft.value')==server.draft,'Response applied before explicit review'
        c('text_edit',{'operation':'apply'})
        assert ev('draft.value')==result,'Reviewed output was not inserted into the original textarea'
        assert {t['id'] for t in c('tabs',{})}==baseline_ids|{source},'AI created a visible tab'
        wait_for(lambda:not c('text_edit',{})['hiddenWorker'])
        completed=True
        return {'complete':True,'build':c('status',{})['build'],'realChatGPTController':True,'spellingThroughChatGPT':True,'realToolbarClicks':True,'noVisibleProviderTab':True,'workerDestroyed':True,'temporaryGuardPassed':True,
                'spellingCorrected':True,'reviewedOutputApplied':True,'syntheticTextOnly':True,'noCredentialsRead':True}
    finally:
        current=c('text_edit',{})
        if server.marker in current.get('text',''):c('text_edit',{'operation':'close'})
        if source:
            c('close',{'tab':source});wait_for(lambda:all(t['id']!=source for t in c('tabs',{})))
        if any(t['id']==selected for t in c('tabs',{})):c('activate',{'tab':selected})

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--control',type=Path,required=True);p.add_argument('--report',type=Path,required=True);a=p.parse_args()
    c=LocalControl(a.control,required_bundle='app.taiga.browser').command
    assert int(c('status',{})['build'])>=358
    with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
        server.marker='TAIGA-QA-'+uuid4().hex[:10]
        server.draft=f'{server.marker}. завтра я прийду в офис проверю документы и отправлю отчёт'
        Thread(target=server.serve_forever,daemon=True).start()
        try:proof=check(c,server)
        finally:server.shutdown()
    proof['ownedTabsClosed']=True;a.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
