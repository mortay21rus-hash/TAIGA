"""Native unloading safety cases; only owned synthetic form fields are read."""
import argparse,importlib.util,io,json,os,pathlib,threading,time,wave
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from urllib.parse import urlsplit,parse_qs
source=pathlib.Path(__file__).resolve().parents[1]
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--probe-only',action='store_true',help='Evaluate the source probe without unloading tabs')
parser.add_argument('--retained-discard',action='store_true',help='Require an engine that unloads retained navigation history')
parser.add_argument('--report',type=pathlib.Path,help='Optional local synthetic-only JSON proof')
args=parser.parse_args()
expected=(pathlib.Path.home()/'Library/Application Support/TAIGA Development/control.json').resolve()
control=pathlib.Path(os.environ.get('TAIGA_CONTROL_FILE',str(expected))).resolve()
if control!=expected or control.parent.name!='TAIGA Development':raise SystemExit('Run only against the isolated TAIGA Development control file')
os.environ['TAIGA_CONTROL_FILE']=str(control)
spec=importlib.util.spec_from_file_location('taiga_mcp',source/'Scripts/taiga_mcp.py')
client=importlib.util.module_from_spec(spec);spec.loader.exec_module(client);c=client.command
class Handler(BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  mode=parse_qs(urlsplit(self.path).query).get('case',['article'])[0]
  if mode=='tone':
   buffer=io.BytesIO()
   with wave.open(buffer,'wb') as audio:
    audio.setparams((1,2,8000,0,'NONE','not compressed'))
    audio.writeframes(bytes(8000*2*5))
   body=buffer.getvalue()
   self.send_response(200);self.send_header('Content-Type','audio/wav');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
   return
  fields={'article':'<p>Plain article</p>','select':'<select id=f><option selected>A</option><option>B</option></select>','multiple':'<select id=f multiple><option selected>A</option><option>B</option></select>','unchanged-select':'<select id=f><option>A</option><option>B</option></select>','controlled':'<input id=f><script>document.querySelector("#f").addEventListener("input",e=>{e.target.defaultValue=e.target.value})</script>','focused-controlled':'<input id=f><script>document.querySelector("#f").addEventListener("input",e=>{e.target.defaultValue=e.target.value})</script>','shadow':'<div id=h></div><script>document.querySelector("#h").attachShadow({mode:"open"}).innerHTML="<textarea id=f></textarea>"</script>','textarea':'<textarea id=f></textarea>'}
  fields.update({'invalid-controlled':fields['controlled'].replace('<input id=f>','<input id=f type=email>'),'controlled-checkbox':'<input id=f type=checkbox><script>document.querySelector("#f").addEventListener("change",e=>{e.target.defaultChecked=e.target.checked})</script>','pristine-text':'<input id=f value=pristine>','pristine-multiple':'<select id=f multiple><option selected>A</option><option>B</option></select>','explicit-default':'<select id=f><option>A</option><option selected>B</option></select>','disabled-default':'<select id=f><option disabled>A</option><option>B</option></select>','size-default':'<select id=f size=3><option>A</option><option>B</option></select>'})
  fields.update({'media':'<video></video>','frame':'<iframe srcdoc="<p>Owned child</p>"></iframe>','audio':'<script>window.qaAudio=new AudioContext()</script>','beforeunload':'<script>window.qaBeforeUnload=e=>{e.preventDefault();e.returnValue=""};addEventListener("beforeunload",window.qaBeforeUnload)</script>','shadow-media':'<div id=h></div><script>document.querySelector("#h").attachShadow({mode:"open"}).innerHTML="<video></video>"</script>','history':'<p>History page</p>','scroll':'<style>body{min-height:12000px}</style><p>Scroll restoration</p>','closed-component':'<taiga-fixture id=h></taiga-fixture><script>document.querySelector("#h").attachShadow({mode:"closed"}).innerHTML="<input>"</script>','oversize-select':'<select id=f>'+('<option>A</option>'*1001)+'</select>','oversize-dom':('<span></span>'*10002)})
  fields.update({'pristine-checkbox':'<input id=f type=checkbox>',
                 'pristine-radio':'<input id=f type=radio name=group>',
                 'changed-checkbox':'<input id=f type=checkbox>',
                 'indeterminate-checkbox':'<input id=f type=checkbox>'})
  fields['same-url-history'] = """<script>
   Object.defineProperty(window, "onbeforeunload", { configurable: true, get() {
    if (!history.state) history.pushState({draft: "owned edit"}, "", location.href);
    return null;
   } });
  </script>"""
  fields['replace-history'] = '<script>history.replaceState({draft:"owned edit"}, "", location.href)</script>'
  fields['dormant-media'] = '<audio preload=none src="/?case=tone"></audio><script>window.qaDocumentRetained=true</script>'
  fields['media-became-active'] = fields['dormant-media'] + """
   <script>let checks=0; window.qaMediaChecks=()=>checks;
   Object.defineProperty(document.querySelector("audio"), "autoplay", {get:()=>++checks>1});
   </script>"""
  frame = f'<iframe src="http://localhost:{self.server.server_port}/?case=article"></iframe>'
  fields['cross-origin-frame'] = frame
  fields['closed-shadow-frame'] = '<div id="h"></div><script>document.querySelector("#h").attachShadow({mode:"closed"}).innerHTML=' + json.dumps(frame) + '</script>'
  body=('<!doctype html><meta charset=utf-8><title>TAIGA memory safety '+mode+'</title>'+fields[mode]+'<button id=done>Done</button>').encode()
  self.send_response(200);self.send_header('Content-Type','text/html');self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(body)
server=ThreadingHTTPServer(('127.0.0.1',0),Handler);threading.Thread(target=server.serve_forever,daemon=True).start()
baseline={k:c(k,{}) for k in ['tabs','settings','extensions']};assert c('status',{})['profile']=='agent';owned=[];report={'personalBrowserTouched':False,'cases':{}}
def gettab(tab):return next(t for t in c('tabs',{}) if t['id']==tab)
def evaluate(tab,js):return c('evaluate',{'tab':tab,'expression':js})
def field(mode):return 'document.querySelector("#h").shadowRoot.querySelector("#f")' if mode=='shadow' else 'document.querySelector("#f")'
try:
 control=c('open',{'url':f'http://127.0.0.1:{server.server_port}/?case=article'})['id'];owned.append(control)
 modes=['article','select','multiple','unchanged-select','controlled','focused-controlled','shadow','textarea','invalid-controlled','controlled-checkbox','pristine-text','pristine-multiple','explicit-default','disabled-default','size-default','pristine-checkbox','pristine-radio','changed-checkbox','indeterminate-checkbox']
 if not args.probe_only:modes+=['media','dormant-media','media-became-active','frame','cross-origin-frame','closed-shadow-frame','audio','beforeunload','shadow-media','history','same-url-history','replace-history','scroll','closed-component','oversize-select','oversize-dom']
 for mode in modes:
  tab=c('open',{'url':f'http://127.0.0.1:{server.server_port}/?case={mode}'})['id'];owned.append(tab)
  for _ in range(100):
   if not gettab(tab)['loading'] and evaluate(tab,'document.readyState==="complete"&&document.title==='+json.dumps('TAIGA memory safety '+mode)):break
   time.sleep(.05)
  else:raise TimeoutError(mode)
  if mode=='history':
   c('navigate',{'tab':tab,'url':f'http://127.0.0.1:{server.server_port}/?case=history&second=1'})
   for _ in range(100):
    if not gettab(tab)['loading'] and evaluate(tab,'location.search.includes("second=1")&&document.readyState==="complete"'):break
    time.sleep(.05)
  if mode=='scroll':evaluate(tab,'scrollTo(0,1450);true')
  if mode in ('dormant-media','media-became-active'):
   for _ in range(100):
    if evaluate(tab,'document.querySelector("audio").networkState === HTMLMediaElement.NETWORK_IDLE'):break
    time.sleep(.05)
   else:raise TimeoutError('The audio fixture did not defer loading')
  target=c('cdp',{'tab':tab,'method':'Target.getTargetInfo'})['targetInfo']['targetId']
  if mode in ['select','multiple']:evaluate(tab,field(mode)+'.options[1].selected=true;true')
  elif mode in ['controlled','focused-controlled','invalid-controlled','shadow','textarea']:
   evaluate(tab,field(mode)+'.focus();true');c('cdp',{'tab':tab,'method':'Input.insertText','params':{'text':'taiga-unsaved-draft'}})
   if mode!='focused-controlled':evaluate(tab,'document.querySelector("#done").focus();true')
  elif mode=='changed-checkbox':evaluate(tab,field(mode)+'.checked=true;true')
  elif mode=='indeterminate-checkbox':evaluate(tab,field(mode)+'.indeterminate=true;true')
  elif mode=='controlled-checkbox':
   point=evaluate(tab,'(()=>{const r=document.querySelector("#f").getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()')
   for typ in ['mousePressed','mouseReleased']:c('cdp',{'tab':tab,'method':'Input.dispatchMouseEvent','params':{'type':typ,'x':point['x'],'y':point['y'],'button':'left','clickCount':1}})
   evaluate(tab,'document.querySelector("#done").focus();true')
  snapshot='(()=>{const f='+field(mode)+';return f?{value:f.value,checked:f.checked??null,indeterminate:f.indeterminate??null,selection:f.options?[...f.options].map(o=>o.selected):null}:null})()'
  state_before=evaluate(tab,snapshot) if mode!='article' else None
  before=evaluate(tab,'(()=>{const f='+field(mode)+';return f?{value:f.value,defaultValue:f.defaultValue??null,userValid:f.matches(":user-valid"),userInvalid:f.matches(":user-invalid"),focused:(f.getRootNode().activeElement===f)}:null})()') if mode!='article' else None
  expected=mode in ['select','multiple','controlled','focused-controlled','shadow','textarea','invalid-controlled','controlled-checkbox','changed-checkbox','indeterminate-checkbox','media','dormant-media','media-became-active','frame','cross-origin-frame','closed-shadow-frame','audio','beforeunload','shadow-media','history','same-url-history','replace-history','closed-component','oversize-select','oversize-dom']
  if args.probe_only:
   script=(source/'Resources/memory-activity.js').read_text();probe=evaluate(tab,'('+script+')()');protected=bool(probe['forms'] or probe['media'])
   report['cases'][mode]={'before':before,'stateBefore':state_before,'probeProtected':protected,'expectedProtected':expected,'passed':protected==expected,'originalFormUnmodified':mode=='article' or evaluate(tab,snapshot)==state_before}
   continue
  c('activate',{'tab':control});result=c('memory',{'operation':'trim','tab':tab})
  for _ in range(100):
   if not gettab(tab)['live'] or result['results'][0]['action'] in ('protected','frozen','discarded'):break
   time.sleep(.04)
  remained_live=gettab(tab)['live']
  report['cases'][mode]={'before':before,'action':result['results'][0]['action'],'remainedLive':remained_live,'expectedProtected':expected,'passed':remained_live==expected}
  if mode=='dormant-media':
   was_frozen=gettab(tab)['frozen']
   c('activate',{'tab':tab})
   retained=c('cdp',{'tab':tab,'method':'Target.getTargetInfo'})['targetInfo']['targetId']==target
   report['cases'][mode].update(wasFrozen=was_frozen,sameDocument=retained and evaluate(tab,'window.qaDocumentRetained'))
   report['cases'][mode]['passed'] &= was_frozen and report['cases'][mode]['sameDocument'] and not gettab(tab)['frozen']
   evaluate(tab,'(()=>{const audio=document.querySelector("audio");audio.loop=true;return audio.play().then(()=>true)})()')
   c('activate',{'tab':control})
   before_playback=evaluate(tab,'document.querySelector("audio").currentTime')
   playing=c('memory',{'operation':'trim','tab':tab})['results'][0]['action']
   time.sleep(.4)
   after_playback=evaluate(tab,'(()=>{const audio=document.querySelector("audio");return {paused:audio.paused,time:audio.currentTime,duration:audio.duration}})()')
   continued=not after_playback['paused'] and (after_playback['time']-before_playback)%after_playback['duration']>.1
   report['cases'][mode].update(playingAction=playing,playbackAdvanced=continued)
   report['cases'][mode]['passed'] &= playing=='protected' and continued
  if mode=='media-became-active':
   checked_twice=evaluate(tab,'window.qaMediaChecks()>=2')
   report['cases'][mode]['checkedTwice']=checked_twice
   report['cases'][mode]['passed'] &= result['results'][0]['action']=='protected' and not gettab(tab)['frozen'] and checked_twice
  if mode in ['history','same-url-history','replace-history']:
   sleeping=gettab(tab);c('activate',{'tab':tab})
   for _ in range(100):
    if not gettab(tab).get('discarded') and not gettab(tab)['loading']:break
    time.sleep(.04)
   history=c('cdp',{'tab':tab,'method':'Page.getNavigationHistory'})['entries']
   expected_entries = 1 if mode=='replace-history' else 2
   retained=args.retained_discard and expected_entries>1
   was_asleep=sleeping.get('discarded',False) if retained else sleeping['frozen']
   resumed=not gettab(tab)['frozen'] and not gettab(tab).get('discarded',False)
   report['cases'][mode].update(wasFrozen=sleeping['frozen'],wasDiscarded=sleeping.get('discarded',False),historyEntries=len(history),unfrozenAfterActivation=resumed)
   report['cases'][mode]['passed'] &= was_asleep and len(history)==expected_entries and resumed
   if mode in ('same-url-history','replace-history'):
    intact = evaluate(tab,'history.state?.draft === "owned edit"')
    report['cases'][mode]['sameURLStatePreserved']=intact
    report['cases'][mode]['passed'] &= intact
  if mode=='scroll' and not remained_live:
   report['cases'][mode]['nativeTargetReleased']=target not in [x['targetId'] for x in c('cdp',{'tab':control,'method':'Target.getTargets'})['targetInfos']]
   c('activate',{'tab':tab})
   for _ in range(100):
    try:
     if not gettab(tab)['loading'] and abs(evaluate(tab,'scrollY')-1450)<2:break
    except RuntimeError:pass
    time.sleep(.05)
   report['cases'][mode]['scrollAfterWake']=evaluate(tab,'scrollY');report['cases'][mode]['passed'] &= report['cases'][mode]['nativeTargetReleased'] and abs(report['cases'][mode]['scrollAfterWake']-1450)<2
  if expected and remained_live:
   report['cases'][mode]['statePreserved']=evaluate(tab,snapshot)==state_before
   report['cases'][mode]['passed'] &= report['cases'][mode]['statePreserved']
  if expected and not remained_live:
   c('activate',{'tab':tab})
   for _ in range(100):
    try:
     if not gettab(tab)['loading'] and evaluate(tab,'document.readyState==="complete"&&!!('+field(mode)+')'):break
    except RuntimeError:pass
    time.sleep(.05)
   report['cases'][mode]['valueAfterWake']=evaluate(tab,'('+field(mode)+')?.value??null')
finally:
 for tab in reversed(owned):
  if any(t['id']==tab for t in c('tabs',{})):
   if gettab(tab)['live'] and not gettab(tab).get('discarded'):evaluate(tab,'removeEventListener("beforeunload",window.qaBeforeUnload);true')
   c('close',{'tab':tab})
   for _ in range(100):
    if not any(t['id']==tab for t in c('tabs',{})):break
    time.sleep(.04)
 c('activate',{'tab':next(t['id'] for t in baseline['tabs'] if t['active'])});time.sleep(.1)
 report.update(originalTabsPreserved=[t['id'] for t in c('tabs',{})]==[t['id'] for t in baseline['tabs']],originalSelectionRestored=next(t['id'] for t in c('tabs',{}) if t['active'])==next(t['id'] for t in baseline['tabs'] if t['active']),settingsPreserved=c('settings',{})==baseline['settings'],extensionsPreserved=c('extensions',{})==baseline['extensions'])
 server.shutdown();server.server_close()
 if args.report:
  args.report.parent.mkdir(parents=True,exist_ok=True);args.report.write_text(json.dumps(report,indent=2)+'\n');args.report.chmod(0o600)
print(json.dumps(report,indent=2),flush=True)
assert report['originalTabsPreserved'] and report['settingsPreserved'] and report['extensionsPreserved']
assert all(x['passed'] for x in report['cases'].values()),'Native tab did not respect expected form and lifecycle behavior'
assert all(x.get('originalFormUnmodified',True) for x in report['cases'].values()),'Probe changed the form'
