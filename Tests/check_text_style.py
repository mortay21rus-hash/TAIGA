"""Exercise the real web rewrite controller against an owned TLS chat, never a real account."""
import argparse
import base64
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import ssl
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from check_webrtc import native_test_profile, wait_for

class Page(BaseHTTPRequestHandler):
    def log_message(self,*_):pass
    def do_POST(self):
        self.server.submitted.append(self.rfile.read(int(self.headers.get('Content-Length',0))).decode())
        self.send_response(204);self.end_headers()
    def do_GET(self):
        if self.headers.get('Host','').startswith('chatgpt.com'):
            body='''<!doctype html><meta charset="utf-8"><title>Owned chat service</title>
            <button aria-label="Выйти из режима временного чата">Temporary</button><main><form><div class="ProseMirror" data-composer-markdown role="textbox" contenteditable="true"></div><button type="button" aria-label="Отправить" disabled>Send</button><button type="button" aria-label="Start voice conversation" onclick="window.voiceClicks++">Voice</button></form></main>
            <script>window.sent=[];window.voiceClicks=0;document.querySelector('[data-composer-markdown]').addEventListener('input',()=>setTimeout(()=>document.querySelector('form button').disabled=false,250));document.querySelector('form button').onclick=()=>{
              sent.push(document.querySelector('[data-composer-markdown]').innerText);fetch('/submitted',{method:'POST',body:sent.at(-1)});
              const stop=document.createElement('button');stop.dataset.testid='stop-button';document.body.append(stop);
              const reply=document.createElement('div');reply.dataset.talvtTurnState='streaming';
              reply.innerHTML='<div><h4 data-conversation-role="assistant">ChatGPT</h4><div data-response-body="owned"><div data-markdown-text-style="assistant-message">Исправленный ясный текст</div></div></div>';document.querySelector('main').append(reply);
              document.querySelector('[data-composer-markdown]').innerText='';setTimeout(()=>{stop.remove();reply.dataset.talvtTurnState='complete';},1500);
            };</script>'''
            if not self.server.temporaryEnabled:
                body=body.replace('aria-label="Выйти из режима временного чата"','aria-label="Включить временный чат"')
        else:
            body='''<!doctype html><meta charset="utf-8"><title>Owned rewrite source</title>
            <textarea id="draft">плохой текст</textarea>'''
        data=body.encode();self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8')
        self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)

def check(c,port,server):
    source=c('open',{'url':f'https://127.0.0.1:{port}/'})['id']
    ev=lambda expression:c('evaluate',{'tab':source,'expression':expression})
    wait_for(lambda:ev('document.readyState==="complete" && !!document.querySelector("textarea")'))
    ev('draft.focus();draft.select();true')
    assert c('text_edit',{'operation':'capture','tab':source})['text']=='плохой текст'
    assert not any('chatgpt.com' in t['url'] for t in c('tabs',{})), 'Capture opened the external provider'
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
        point=visit(root);assert point,label
        for kind in ['mousePressed','mouseReleased']:c('cdp',{'tab':source,'method':'Input.dispatchMouseEvent','params':{'type':kind,'button':'left','clickCount':1,**point}})
    click('Редактировать');click('Исправить ошибки')
    wait_for(lambda:(lambda v:v['busy'] or v['text']!='плохой текст' or bool(v['message']))(c('text_edit',{})))
    wait_for(lambda:c('text_edit',{})['busy'] is False)
    result=c('text_edit',{})
    assert result['text']=='Исправленный ясный текст',result
    assert ev('draft.value')=='плохой текст', 'AI response applied without review'
    assert not any('chatgpt.com' in t['url'] for t in c('tabs',{})), 'Rewrite exposed an extra ChatGPT tab'
    assert len(server.submitted)==1 and '<taiga_text>\nплохой текст\n</taiga_text>' in server.submitted[0]
    assert 'Исправь только орфографию' in server.submitted[0], 'Spelling did not use ChatGPT'
    assert next(t['id'] for t in c('tabs',{}) if t['active'])==source
    wait_for(lambda:not c('text_edit',{})['hiddenWorker'])
    click('Редактировать');click('Открыть в редакторе')
    root=c('cdp',{'tab':source,'method':'DOM.getDocument','params':{'depth':-1,'pierce':True}})['root']
    def editor(node):
        attrs=node.get('attributes',[]);attrs=dict(zip(attrs[::2],attrs[1::2]))
        if attrs.get('aria-label')=='Редактируемый текст':return node['nodeId']
        for child in node.get('children',[])+node.get('shadowRoots',[]):
            found=editor(child)
            if found:return found
    obj=c('cdp',{'tab':source,'method':'DOM.resolveNode','params':{'nodeId':editor(root)}})['object']['objectId']
    shown=c('cdp',{'tab':source,'method':'Runtime.callFunctionOn','params':{'objectId':obj,'functionDeclaration':'function(){return this.innerText}','returnByValue':True}})['result']['value']
    assert shown=='Исправленный ясный текст','Opening the editor discarded the reviewed result'
    click('Заменить');wait_for(lambda:not c('text_edit',{})['open'])
    assert ev('draft.value')=='Исправленный ясный текст'
    c('activate',{'tab':source});ev('draft.focus();draft.select();true')
    c('text_edit',{'operation':'capture','tab':source});server.temporaryEnabled=False
    c('text_edit',{'operation':'improve'});wait_for(lambda:c('text_edit',{})['busy'] is False)
    result=c('text_edit',{})
    assert result['text']=='Исправленный ясный текст' and 'Временный чат' in result['message'],result
    assert len(server.submitted)==1, 'Ordinary chat accepted a draft'
    assert not any('chatgpt.com' in t['url'] for t in c('tabs',{}))
    wait_for(lambda:not c('text_edit',{})['hiddenWorker'])
    c('text_edit',{'operation':'close'})
    server.temporaryEnabled=True
    c('miniapps',{'operation':'open','id':'chatgpt','voice':True})
    panel=c('miniapps',{})['chat']['tab'] if 'chat' in c('miniapps',{}) else 'panel-agent'
    wait_for(lambda:c('evaluate',{'tab':panel,'expression':'window.voiceClicks===1'}))
    assert 'temporary-chat=true' in c('evaluate',{'tab':panel,'expression':'location.href'})
    c('miniapps',{'operation':'close','id':'chatgpt'})
    wait_for(lambda:not c('chat',{})['live'])
    server.temporaryEnabled=False
    c('miniapps',{'operation':'open','id':'chatgpt','voice':True})
    wait_for(lambda:c('evaluate',{'tab':panel,'expression':'document.readyState==="complete" && typeof voiceClicks==="number"'}))
    import time
    time.sleep(.8)
    assert c('evaluate',{'tab':panel,'expression':'voiceClicks'})==0
    c('miniapps',{'operation':'close','id':'chatgpt'})
    wait_for(lambda:not c('chat',{})['live'])
    c('close',{'tab':source})
    return {'complete':True,'ownedTLSProviderOnly':True,'realRewriteController':True,'noVisibleProviderTab':True,'spellingThroughChatGPT':True,'trustedToolbarRewrite':True,'transientWorkerDestroyed':True,'delayedSendReadiness':True,'explicitSendOnly':True,'previewBeforeApply':True,'appliedToOriginalField':True,'realChatGPTQualityNotTested':True,'temporaryModeRequiredBeforeSending':True,'panelTemporaryByDefault':True,'voiceRequiresTemporaryMode':True}

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--report',type=Path,required=True);args=p.parse_args()
    with TemporaryDirectory(prefix='taiga-style-fixture-') as tmp:
        cert,key=Path(tmp)/'cert.pem',Path(tmp)/'key.pem'
        subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1','-subj','/CN=Owned TAIGA style fixture','-addext','subjectAltName=DNS:chatgpt.com,IP:127.0.0.1','-keyout',str(key),'-out',str(cert)],check=True,capture_output=True)
        public=subprocess.check_output(['openssl','x509','-in',str(cert),'-pubkey','-noout'])
        der=subprocess.run(['openssl','pkey','-pubin','-outform','DER'],input=public,capture_output=True,check=True).stdout
        spki=base64.b64encode(hashlib.sha256(der).digest()).decode()
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);context.load_cert_chain(cert,key)
        with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
            server.temporaryEnabled=True;server.submitted=[]
            server.socket=context.wrap_socket(server.socket,server_side=True);Thread(target=server.serve_forever,daemon=True).start()
            try:
                flags=[f'--host-resolver-rules=MAP chatgpt.com 127.0.0.1:{server.server_port}','--ignore-certificate-errors-spki-list='+spki]
                with native_test_profile(args.app,flags,foreground=True) as (c,_):proof=check(c,server.server_port,server)
            finally:server.shutdown()
    proof['cleanNativeExit']=True;args.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
