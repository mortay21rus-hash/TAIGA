"""A page's automatic app redirect must retain its usable web fallback."""
import argparse
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import json
from pathlib import Path
import sys
from threading import Thread
import time

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Scripts'))
from check_webrtc import native_command,wait_for
from taiga_update import write_json

BODY=b'''<!doctype html><title>TAIGA protocol fallback</title>
<p id="fallback">The web page stays usable.</p>
<a id="mail" href="mailto:qa@example.invalid">Open mail application</a>
<a id="popup" target="_blank" href="mailto:qa@example.invalid">Open app in popup</a>
<script>
if(location.search==='?automatic') setTimeout(()=>location.href='taiga-qa-unregistered://automatic',100);
if(location.search==='?frame') {let f=document.createElement('iframe');f.src='taiga-qa-unregistered://frame';document.body.append(f);}
</script>'''
class Page(BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8');self.send_header('Content-Length',str(len(BODY)));self.end_headers();self.wfile.write(BODY)

def exercise(app,report):
 result={'build':None,'personalProfileTouched':False,'cases':[]}
 with ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
  Thread(target=server.serve_forever,daemon=True).start()
  try:
   with native_command(app) as c:
    result['build']=int(c('status',{})['build'])
    c('settings',{'autoTranslate':False})
    baseline=c('tabs',{});selected=next(t['id'] for t in baseline if t['active'])
    for mode in ('automatic','frame'):
     url=f'http://127.0.0.1:{server.server_port}/?{mode}'
     tab=c('open',{'url':url})['id']
     try:
      def read(expression):
       # The interactive evaluate action grants transient user activation.
       reply=c('cdp',{'tab':tab,'method':'Runtime.evaluate','params':{
        'expression':expression,'returnByValue':True,'userGesture':False}})
       return reply.get('result',{}).get('value')
      wait_for(lambda:read("document.getElementById('fallback')!==null"))
      time.sleep(.5)
      diagnostics=c('diagnostics',{})
      failed=[e for e in diagnostics if e.get('tab')==tab and e.get('code')==-302]
      outcome={'case':mode,'unknownProtocolErrors':len(failed),'nativeSheetOpen':c('geometry',{'diagnostics':True})['attachedSheetOpen'],'webFallbackRetained':read("document.getElementById('fallback')!==null && location.protocol==='http:'")}
      result['cases'].append(outcome)
      if report:write_json(report,result)
      assert not failed,'Automatic app redirect reached ERR_UNKNOWN_URL_SCHEME instead of retaining its web fallback'
      assert outcome['webFallbackRetained'] and not outcome['nativeSheetOpen']
     finally:
      c('close',{'tab':tab});wait_for(lambda:all(t['id']!=tab for t in c('tabs',{})))
    c('activate',{'tab':selected})
    assert c('tabs',{})==baseline
    result['originalSessionExact']=True;result['keychainUIBlocked']=c('geometry',{})['keychainUIBlocked']
  finally:server.shutdown()
 if report:write_json(report,result)
 print(json.dumps(result))

if __name__=='__main__':
 parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('app',type=Path);parser.add_argument('--report',type=Path)
 args=parser.parse_args();exercise(args.app,args.report)
