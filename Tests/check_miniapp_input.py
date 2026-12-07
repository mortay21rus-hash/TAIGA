"""Hardware-style Enter in authored mini-app chat pages; no real messages."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import base64
import hashlib
from pathlib import Path
import ssl
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from check_webrtc import native_test_profile, wait_for


class ChatFixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = '''<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>Owned mini-app keyboard</title><style>textarea{width:90%;height:150px}</style>
        <form><textarea id="draft" class="input-message-input" placeholder="Сообщение" aria-label="Owned draft"></textarea>
        <button type="button" class="btn-send" data-testid="send-button"
                aria-label="Send message">Send</button></form><input id="other">
        <script>if(location.hostname==='chatgpt.com')document.querySelector('textarea').id='prompt-textarea';
        window.draft=document.querySelector('textarea');window.sent=[];window.keys=[];
        document.addEventListener('keydown',e=>keys.push({key:e.key,trusted:e.isTrusted,composing:e.isComposing}));
        document.querySelector('button').addEventListener('click',()=>{
          sent.push(draft.value);draft.value='';
        });</script>'''.encode('utf-8')
        if self.headers.get('Host','').startswith('web.max.ru'):
            body='''<!doctype html><meta charset="utf-8"><title>Owned MAX keyboard</title>
            <div class="composerContainer"><div class="composer"><div class="input"><div class="editorInput"><div class="contenteditable" role="textbox" contenteditable="" placeholder="Сообщение"><p><br></p></div></div></div>
            <button type="button" aria-label="Отправить сообщение">Send</button></div></div><input id="other">
            <script>window.draft=document.querySelector('[role=textbox]');window.sent=[];
            document.querySelector('button').onclick=()=>{sent.push(draft.innerText);draft.innerHTML='<p><br></p>';};</script>'''.encode('utf-8')
        if self.headers.get('Host','').startswith('web.telegram.org'):
            body='''<!doctype html><meta charset="utf-8"><title>Owned Telegram A keyboard</title>
            <div class="Composer is-chat-composer"><div class="composer-wrapper"><div class="message-input-wrapper"><div id="message-input-text"><div class="shared-canvas-container"><div class="custom-scroll input-scroller"><div class="input-scroller-content"><div id="editable-message-text" class="form-control ProseMirror" role="textbox" contenteditable="true"></div></div></div></div></div></div>
            <button type="button" class="Button send main-button default secondary round click-allowed" aria-label="Написать"><i class="icon icon-new-send main-button-state-icon"></i>Send</button></div></div><input id="other">
            <script>window.draft=document.querySelector('[role=textbox]');window.sent=[];
            document.querySelector('button').onmousedown=()=>{sent.push(draft.innerText);draft.textContent='';};</script>'''.encode('utf-8')
        if self.path=='/?touch=1' and self.headers.get('Host','').startswith('web.telegram.org'):
            body=body.replace(b'.onmousedown=',b'.onclick=')
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(c, port):
    baseline = c('miniapps', {})
    report = {'build': c('status', {})['build'], 'onlyOwnedChatPages': True,
              'externalMessagesSent': False, 'cases': []}
    for host in ['web.telegram.org', 'web.telegram.org', 'web.max.ru', 'chatgpt.com', 'vk.ru', 'www.avito.ru', 'mail.yandex.ru']:
        touch = host=='web.telegram.org' and any(x['host']==host for x in report['cases'])
        suffix = '?touch=1' if touch else ''
        c('miniapps', {'operation': 'add', 'title': 'Owned input', 'url': f'https://{host}:{port}/{suffix}'})
        catalog = c('miniapps', {})
        added = next(a for a in catalog['apps'] if a['id'] not in {x['id'] for x in baseline['apps']})
        c('miniapps', {'operation': 'open', 'id': added['id']})
        tab = next(a for a in c('miniapps', {})['apps'] if a['id'] == added['id'])['tab']
        def ev(expression):
            return c('evaluate', {'tab': tab, 'expression': expression})
        def key(shift=False):
            c('cdp', {'tab': tab, 'method': 'Input.dispatchKeyEvent', 'params': {
                'type': 'keyDown', 'key': 'Enter', 'code': 'Enter',
                'windowsVirtualKeyCode': 13, 'nativeVirtualKeyCode': 36, 'modifiers': 8 if shift else 0,
                'text': '\r'}})
            c('cdp', {'tab': tab, 'method': 'Input.dispatchKeyEvent', 'params': {
                'type': 'keyUp', 'key': 'Enter', 'code': 'Enter',
                'windowsVirtualKeyCode': 13, 'nativeVirtualKeyCode': 36, 'modifiers': 8 if shift else 0}})
        try:
            try:
                wait_for(lambda: ev('document.readyState==="complete" && !!window.draft'))
            except TimeoutError:
                print(json.dumps({'host': host, 'page': ev('({url:location.href,title:document.title,error:document.body?.innerText?.slice(0,200)})')}), flush=True)
                raise
            ev('draft.focus();true')
            c('cdp', {'tab': tab, 'method': 'Input.insertText', 'params': {'text': 'Owned Russian текст'}})
            key(shift=True)
            assert ev('sent.length') == 0, 'Shift+Enter sent a message'
            assert '\n' in ev('draft.tagName==="TEXTAREA"?draft.value:draft.innerText'), 'Shift+Enter did not insert a line break'
            key()
            if host == 'mail.yandex.ru':
                assert ev('sent.length') == 0, 'Ordinary mail editing must not send on Enter'
            else:
                assert ev('sent.length') == 1, host + ': Enter did not send exactly one owned message'
                assert 'Owned Russian' in ev('sent[0]')
                ev('other.focus();true'); key()
                assert ev('sent.length') == 1, 'Enter outside a chat editor sent a message'
            report['cases'].append({'host': host, 'passed': True, 'telegramActivation': ('click' if touch else 'mousedown') if host=='web.telegram.org' else None})
        finally:
            c('miniapps', {'operation': 'remove', 'id': added['id']})
            wait_for(lambda: all(a['id'] != added['id'] for a in c('miniapps', {})['apps']))
    report['complete'] = True
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    hosts = ['web.telegram.org', 'web.max.ru', 'chatgpt.com', 'vk.ru', 'www.avito.ru', 'mail.yandex.ru']
    with TemporaryDirectory(prefix='taiga-input-fixture-') as temporary:
        cert, keyfile = Path(temporary) / 'cert.pem', Path(temporary) / 'key.pem'
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
            '-subj', '/CN=Owned TAIGA keyboard fixture', '-addext',
            'subjectAltName=' + ','.join('DNS:' + h for h in hosts),
            '-keyout', str(keyfile), '-out', str(cert)], check=True, capture_output=True)
        public = subprocess.check_output(['openssl', 'x509', '-in', str(cert), '-pubkey', '-noout'])
        der = subprocess.run(['openssl', 'pkey', '-pubin', '-outform', 'DER'], input=public,
                             capture_output=True, check=True).stdout
        spki = base64.b64encode(hashlib.sha256(der).digest()).decode()
        flags = ['--host-resolver-rules=' + ', '.join('MAP ' + h + ' 127.0.0.1' for h in hosts),
                 '--ignore-certificate-errors-spki-list=' + spki]
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, keyfile)
        with ThreadingHTTPServer(('127.0.0.1', 0), ChatFixture) as server:
            server.socket = context.wrap_socket(server.socket, server_side=True)
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                with native_test_profile(args.app, flags, foreground=True) as (c, _):
                    proof = check(c, server.server_port)
            finally:
                server.shutdown()
    proof['cleanNativeExit'] = True
    args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof))
