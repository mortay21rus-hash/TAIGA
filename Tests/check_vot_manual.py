"""Actual VOT background module, one-time manual migration and restart persistence."""
import argparse
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
from check_webrtc import native_test_profile,wait_for
from vot_native_context import extension_context,evaluate_isolated

class Page(BaseHTTPRequestHandler):
    def log_message(self,*_):pass
    def do_GET(self):
        data=b'<!doctype html><html lang="ru"><title>Owned VOT preferences</title><video controls></video></html>'
        self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8');self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)

def check(c,restart,port):
    extension=next(e['id'] for e in c('extensions',{})['extensions'] if e.get('name') == 'TAIGA · Перевод видео')
    def page():
        tab=c('open',{'url':f'http://127.0.0.1:{port}/owned.mp4.html'})['id']
        wait_for(lambda:c('evaluate',{'tab':tab,'expression':'document.readyState==="complete"'}))
        return tab,extension_context(c,tab,extension)
    tab,world=page()
    def ev(body):return evaluate_isolated(c,tab,world,body)
    assert ev('return await GM.getValue("autoTranslate");') is False
    assert ev('return await GM.getValue("taigaManualVideoPreferenceVersion");')==1
    ev('await GM.setValue("autoTranslate",true);await GM.setValue("useLivelyVoice",true);await GM.setValue("taigaOwnedKeep","preserve");return true;')
    restart();tab,world=page()
    assert ev('return await GM.getValue("autoTranslate");') is True,'Explicit later choice reset on restart'
    ev('await GM.deleteValue("taigaManualVideoPreferenceVersion");return true;')
    restart();tab,world=page()
    assert ev('return await GM.getValue("autoTranslate");') is False
    assert ev('return await GM.getValue("useLivelyVoice");') is True
    assert ev('return await GM.getValue("taigaOwnedKeep");')=='preserve'
    return {'complete':True,'actualVOTBackgroundModule':True,'freshManualDefault':True,
            'existingAutoPreferenceMigrated':True,'liveVoicePreserved':True,
            'laterExplicitChoiceSurvivesRestart':True,'noRealVideoOrAuthTokenUsed':True}

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--report',type=Path,required=True);args=p.parse_args()
    with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
        Thread(target=server.serve_forever,daemon=True).start()
        try:
            with native_test_profile(args.app,foreground=True) as (c,restart):proof=check(c,restart,server.server_port)
        finally:server.shutdown()
    proof['cleanNativeExit']=True;args.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
