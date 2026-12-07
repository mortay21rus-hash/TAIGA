"""Native selected-text editing, safe exclusions, React-style input and stale-field rejection."""
import argparse
import json
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from check_webrtc import native_test_profile,wait_for

class Page(BaseHTTPRequestHandler):
    def log_message(self,*_):pass
    def do_GET(self):
        body='''<!doctype html><meta charset="utf-8"><title>Owned editor</title>
        <textarea id="draft">Первый плохой текст последний</textarea>
        <div id="rich" contenteditable="true">Было <b>лишнее</b> слово</div>
        <input id="secret" type="password" value="owned-fake-secret">
        <input id="otp" autocomplete="one-time-code" value="123456">
        <script>window.edits=[];document.addEventListener('input',e=>edits.push({id:e.target.id,trusted:e.isTrusted}));</script>'''.encode()
        if self.path=='/frame':
            body='''<!doctype html><meta charset="utf-8"><textarea id="frameDraft">Фреймовый текст</textarea><script>document.addEventListener('input',e=>parent.postMessage({ownedFrameText:e.target.value,trusted:e.isTrusted},'*'));</script>'''.encode()
        else:
            body+=f'''<iframe id="ownedFrame" src="http://localhost:{self.server.server_port}/frame" style="display:block;width:500px;height:180px"></iframe><script>addEventListener('message',e=>{{if(e.source===ownedFrame.contentWindow)window.lastFrameInput=e.data;}});</script>'''.encode()
        self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)

def check(c,port):
    tab=c('open',{'url':f'http://editor.test:{port}/'})['id']
    def ev(s):return c('evaluate',{'tab':tab,'expression':s})
    def edit(operation,**kwargs):return c('text_edit',{'operation':operation,'tab':tab,**kwargs})
    wait_for(lambda:ev('document.readyState==="complete" && !!document.querySelector("#draft")'))
    assert ev('window.isSecureContext') is False
    try:
        ev('draft.focus();draft.setSelectionRange(7,19);true')
        captured=edit('capture')
        assert captured['text']=='плохой текст',captured
        assert captured['nativeSpelling'] is True
        edit('apply',text='понятный текст')
        assert ev('draft.value')=='Первый понятный текст последний'
        assert ev('edits.some(e=>e.id==="draft"&&e.trusted)') is True
        ev('draft.focus();draft.setSelectionRange(0,6);true');edit('capture')
        ev('draft.value="Изменено пользователем";true')
        try:edit('apply',text='Не применять')
        except RuntimeError:pass
        else:raise AssertionError('Stale textarea was replaced')
        assert ev('draft.value')=='Изменено пользователем'
        edit('close')
        ev('rich.focus();const r=document.createRange();r.selectNodeContents(rich.querySelector("b"));getSelection().removeAllRanges();getSelection().addRange(r);true')
        assert edit('capture')['text']=='лишнее'
        edit('apply',text='нужное')
        assert ev('rich.innerText')=='Было нужное слово'
        for element in ['secret','otp']:
            ev(f'{element}.focus();{element}.select();true')
            try:edit('capture')
            except RuntimeError:pass
            else:raise AssertionError('Sensitive field accepted: '+element)
        rect=ev('(()=>{ownedFrame.scrollIntoView();const rect=ownedFrame.getBoundingClientRect();return {x:rect.left+35,y:rect.top+18};})()')
        for event in ['mousePressed','mouseReleased']:
            c('cdp',{'tab':tab,'method':'Input.dispatchMouseEvent','params':{'type':event,**rect,'button':'left','clickCount':1}})
        try:
            assert edit('capture')['text']=='Фреймовый текст'
        except RuntimeError:
            print(json.dumps({'rootFocus':ev('({tag:document.activeElement?.tagName,id:document.activeElement?.id,focus:document.hasFocus(),rect:ownedFrame.getBoundingClientRect().toJSON()})'),
                              'tree':c('cdp',{'tab':tab,'method':'Page.getFrameTree'}),
                              'targets':c('cdp',{'tab':tab,'method':'Target.getTargets'})}),flush=True)
            raise
        edit('apply',text='Исправлено во фрейме')
        assert wait_for(lambda:ev('window.lastFrameInput?.ownedFrameText==="Исправлено во фрейме" && window.lastFrameInput?.trusted'))
        ev('(()=>{const f=document.createElement("iframe");f.src="http://dynamic.test:{port}/frame";document.body.append(f);return true;})()'.replace("{port}",str(port)))
        def dynamic_target():
            return next((t['targetId'] for t in c('cdp',{'tab':tab,'method':'Target.getTargets'})['targetInfos'] if t.get('type')=='iframe' and t.get('url')==f'http://dynamic.test:{port}/frame'),None)
        target=wait_for(dynamic_target)
        session=c('cdp',{'tab':tab,'method':'Target.attachToTarget','params':{'targetId':target,'flatten':True}})['sessionId']
        def dynamic_installed():
            return c('cdp',{'tab':tab,'sessionId':session,'method':'Runtime.evaluate','params':{'expression':"(()=>{const e=document.querySelector('textarea');if(e){e.focus();e.select();}return !!document.querySelector('taiga-text-tools') && typeof globalThis.__taigaTextToolsBridge==='undefined';})()",'returnByValue':True}}).get('result',{}).get('value') is True
        assert wait_for(dynamic_installed), 'Late cross-process frame did not receive the isolated toolbar'
        c('cdp',{'tab':tab,'method':'Target.detachFromTarget','params':{'sessionId':session}})
        return {'complete':True,'crossSiteIframe':True,'dynamicIframeToolbar':True,'nativeSpelling':True,'selectionOnly':True,'trustedInput':True,
                'contentEditable':True,'staleFieldRejected':True,'passwordAndOTPExcluded':True,'externalTextSent':False}
    finally:
        edit('close');c('close',{'tab':tab})

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--report',type=Path,required=True);args=p.parse_args()
    with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
        Thread(target=server.serve_forever,daemon=True).start()
        try:
            with native_test_profile(args.app,['--site-per-process','--host-resolver-rules=MAP editor.test 127.0.0.1, MAP dynamic.test 127.0.0.1'],foreground=True) as (c,_):proof=check(c,server.server_port)
        finally:server.shutdown()
    proof['cleanNativeExit']=True;args.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
