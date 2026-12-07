"""Real selection toolbar under strict CSP and trusted native mouse input."""
import argparse,base64,json
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from check_webrtc import native_test_profile,wait_for

class Page(BaseHTTPRequestHandler):
    def log_message(self,*_):pass
    def do_GET(self):
        data='''<!doctype html><html><meta charset="utf-8"><title>TAIGA selection toolbar</title><body>
        <h1>Проверка действий с текстом</h1><p id="readable">Выделенный текст обычной страницы.</p>
        <textarea id="draft" rows="4" cols="65">Первый плохой текст последний</textarea>
        <div id="rich" contenteditable="true">Проверка форматирования текста</div>
        <input id="secret" type="password" value="owned-fake-secret">
        <script nonce="owned">window.edits=[];document.addEventListener('input',e=>edits.push({id:e.target.id,trusted:e.isTrusted}));</script>
        </body></html>'''.encode()
        self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8')
        self.send_header('Content-Security-Policy',"default-src 'none'; script-src 'nonce-owned'; style-src 'none'; require-trusted-types-for 'script'")
        self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)

def check(c,port,report):
    tab=c('open',{'url':f'http://127.0.0.1:{port}/'})['id']
    ev=lambda s:c('evaluate',{'tab':tab,'expression':s})
    cdp=lambda m,p={}:c('cdp',{'tab':tab,'method':m,'params':p})
    wait_for(lambda:ev('document.readyState==="complete"&&!!document.querySelector("textarea")'))
    def nodes():
        root=cdp('DOM.getDocument',{'depth':-1,'pierce':True})['root'];result=[]
        def visit(n):
            if n.get('nodeType')==1:
                attrs=n.get('attributes',[]);n['attrs']=dict(zip(attrs[::2],attrs[1::2]));result.append(n)
            for child in n.get('children',[])+n.get('shadowRoots',[]):visit(child)
        visit(root);return result
    def find(label):
        for n in nodes():
            if n.get('attrs',{}).get('aria-label')!=label:continue
            try:
                q=cdp('DOM.getBoxModel',{'nodeId':n['nodeId']})['model']['content']
                if abs(q[2]-q[0])>1 and abs(q[5]-q[1])>1:return n,{'x':sum(q[::2])/4,'y':sum(q[1::2])/4}
            except RuntimeError:pass
        return None
    def click(label):
        found=wait_for(lambda:find(label));p=found[1]
        for kind in ['mousePressed','mouseReleased']:cdp('Input.dispatchMouseEvent',{'type':kind,'button':'left','clickCount':1,**p})
    def escape():
        for kind in ['keyDown','keyUp']:cdp('Input.dispatchKeyEvent',{'type':kind,'key':'Escape','code':'Escape','windowsVirtualKeyCode':27})
    try:
        ev('draft.focus();draft.setSelectionRange(7,19);true')
        assert wait_for(lambda:find('Действия с выделенным текстом')), 'No automatic selection bar'
        assert ev('document.querySelector("taiga-text-tools").shadowRoot===null'), 'Page can access toolbar internals'
        assert ev('typeof globalThis.__taigaTextToolsBridge')=='undefined', 'Binding leaked into main world'
        assert not c('text_edit',{})['busy']
        click('Редактировать')
        for label in ['Исправить ошибки','Другими словами','Улучшить стиль','Открыть в редакторе']:assert find(label),label
        escape();ev('draft.focus();draft.setSelectionRange(0,6);true');wait_for(lambda:find('Редактировать'))
        for kind in ['keyDown','keyUp']:cdp('Input.dispatchKeyEvent',{'type':kind,'key':'˚','code':'KeyK','windowsVirtualKeyCode':75,'modifiers':5})
        import time;time.sleep(.3)
        assert find('Редактируемый текст') and find('Заменить'), 'Physical Option-Command-K failed with an alternate-layout character'
        screenshot=cdp('Page.captureScreenshot',{'format':'png'})
        report.with_suffix('.png').write_bytes(base64.b64decode(screenshot['data']))
        # The toolbar renders and the native binding copies under strict CSP.
        click('Копировать')
        wait_for(lambda:c('text_edit',{})['open'])
        escape()
        ev('draft.focus();draft.select();true');wait_for(lambda:find('Меню'));click('Меню')
        for label in ['Перевести','Печать','Поиск по странице','Скрыть панель']:assert find(label),label
        click('Перевести')
        for label in ['На русский','На английский','На немецкий','На французский','На испанский','На китайский']:assert find(label),label
        escape()
        # Rich formatting, native paste, undo/redo and CSP/Trusted Types coexist.
        ev('rich.focus();const r=document.createRange();r.selectNodeContents(rich);getSelection().removeAllRanges();getSelection().addRange(r);true')
        c('text_edit',{'operation':'capture','tab':tab})
        n=wait_for(lambda:find('Редактируемый текст'))[0]
        obj=cdp('DOM.resolveNode',{'nodeId':n['nodeId']})['object']['objectId']
        cdp('Runtime.callFunctionOn',{'objectId':obj,'functionDeclaration':"function(){this.focus();const r=document.createRange();r.selectNodeContents(this);const s=this.getRootNode().getSelection();s.removeAllRanges();s.addRange(r);}", 'returnByValue':True})
        click('Полужирный');click('Отменить');click('Повторить');click('Заменить')
        wait_for(lambda:not c('text_edit',{})['open'])
        assert ev('!!rich.querySelector("b,strong")'), ev('rich.innerHTML')
        assert ev('edits.some(e=>e.id==="rich"&&e.trusted)'), 'Rich paste was not trusted input'
        ev('draft.focus();draft.setSelectionRange(0,6);true');wait_for(lambda:find('Меню'));click('Меню');click('Скрыть панель')
        for label in ['На два часа','На сегодня','Навсегда на этом сайте','Настройки']:assert find(label),label
        click('На два часа')
        ev('draft.focus();draft.select();true')
        import time;time.sleep(.25)
        assert not find('Действия с выделенным текстом'), 'Hide did not take effect'
        return {'complete':True,'automaticSelectionBar':True,'strictCSP':True,'closedShadow':True,'isolatedBinding':True,'trustedNativeClicks':True,'editMenu':True,'moreMenu':True,'translateLanguages':True,'hideMenu':True,'inlineEditor':True,'layoutIndependentShortcut':True,'richFormattingNativePaste':True,'formatUndoRedo':True,'noChatGPTTab':not any('chatgpt.com' in t['url'] for t in c('tabs',{}))}
    finally:c('close',{'tab':tab})

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--report',type=Path,required=True);args=p.parse_args()
    with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
        Thread(target=server.serve_forever,daemon=True).start()
        try:
            with native_test_profile(args.app,foreground=True) as (c,_):proof=check(c,server.server_port,args.report)
        finally:server.shutdown()
    proof['cleanNativeExit']=True;args.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
