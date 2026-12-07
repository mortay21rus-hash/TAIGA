"""Native YouTube media/sandbox check; Development Agent, owned public video tab."""
import argparse
import importlib.util
import json
import os
import pathlib
import time
from vot_native_context import extension_context, evaluate_isolated

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--report', type=pathlib.Path, required=True)
parser.add_argument('--main-agent', action='store_true', help='Use only the agent profile of the already-running main app')
parser.add_argument('--reload', action='store_true', help='Also verify extension reload in the owned existing video tab')
args = parser.parse_args()
source = pathlib.Path(__file__).resolve().parents[1]
expected = pathlib.Path.home() / ('Library/Application Support/TAIGA/control.json' if args.main_agent else 'Library/Application Support/TAIGA Development/control.json')
control = pathlib.Path(os.environ.get('TAIGA_CONTROL_FILE', expected)).resolve()
if control != expected.resolve(): raise SystemExit('Only the explicitly selected TAIGA control file is permitted')
os.environ['TAIGA_CONTROL_FILE'] = str(control)
spec = importlib.util.spec_from_file_location('taiga_mcp', source / 'Scripts/taiga_mcp.py')
client = importlib.util.module_from_spec(spec); spec.loader.exec_module(client)
c = client.command
assert c('status', {})['profile'] == 'agent'
baseline = {key: c(key, {}) for key in ['tabs', 'settings', 'extensions']}
selected = next(tab['id'] for tab in baseline['tabs'] if tab['active'])
video_id = 'BHaL5IIIyEg'
url = f'https://www.youtube.com/watch?v={video_id}'
tab = session = None
report = {'scope': 'Native media facade and sandbox computation on a public player, not translated-audio acceptance', 'cases': {}}


def cdp(method, params=None, worker=False):
    fields = {'tab': tab, 'method': method, 'params': params or {}}
    if worker: fields['sessionId'] = session
    return c('cdp', fields)


def worker(expression):
    result = cdp('Runtime.evaluate', {'expression': expression, 'awaitPromise': True, 'returnByValue': True}, True)
    if result.get('exceptionDetails'):
        detail = result['exceptionDetails'].get('exception', {}).get('description', result['exceptionDetails'].get('text', 'Unknown failure')).splitlines()[0][:200]
        if any(word in detail.lower() for word in ['access_token', 'code_verifier', 'authorization', 'cookie']): detail = 'Sensitive error text withheld'
        raise RuntimeError('Owned YouTube probe failed: ' + detail)
    return result.get('result', {}).get('value')


try:
    tab = c('open', {'url': url})['id']
    for _ in range(150):
        ready = c('evaluate', {'tab': tab, 'expression': 'Boolean(document.querySelector("#movie_player")?.getPlayerResponse?.()?.videoDetails?.videoId===' + json.dumps(video_id) + ')'})
        if ready: break
        time.sleep(.2)
    else: raise TimeoutError('The owned YouTube player did not become ready')
    cdp('Runtime.evaluate', {'expression': "(()=>{const v=document.querySelector('video');if(!v)return false;v.muted=true;return v.play().then(()=>true,()=>false)})()", 'awaitPromise': True, 'returnByValue': True, 'userGesture': True})
    for _ in range(200):
        ready = c('evaluate', {'tab': tab, 'expression': "Boolean(document.querySelector('#movie_player')?.getPlayerResponse?.()?.videoDetails?.videoId==='BHaL5IIIyEg'&&document.querySelector('video')?.readyState>=2&&!document.querySelector('#movie_player').classList.contains('ad-showing'))"})
        if ready: break
        time.sleep(.2)
    else: raise TimeoutError('Owned muted YouTube media did not become ready')
    context = cdp('Target.getTargetInfo')['targetInfo'].get('browserContextId'); assert context
    targets = cdp('Target.getTargets')['targetInfos']
    workers = [t for t in targets if t['type'] == 'service_worker' and t.get('browserContextId') == context and t['url'].startswith('chrome-extension://eeeepcodjkbicnbekfopineikgggcglh/')]
    assert len(workers) == 1
    session = cdp('Target.attachToTarget', {'targetId': workers[0]['targetId'], 'flatten': True})['sessionId']
    chrome_tab = worker('chrome.tabs.query({}).then(t=>t.find(x=>x.url===' + json.dumps(url) + ')?.id)'); assert isinstance(chrome_tab, int)
    report['cases']['pageHasNoPrivilegedGlobals'] = c('evaluate', {'tab': tab, 'expression': 'typeof GM_getValue==="undefined"&&typeof GM_xmlhttpRequest==="undefined"&&!globalThis[Symbol.for("taiga.vot.privateBridge")]'}) is True
    probe_source = pathlib.Path(__file__).with_name('vot_youtube_isolation_probe.js').read_text()
    results = worker('chrome.scripting.executeScript({target:{tabId:' + json.dumps(chrome_tab) + '},world:"ISOLATED",func:' + probe_source + ',args:[' + json.dumps(video_id) + ']})')
    details = results[0].get('result'); assert isinstance(details, dict)
    report['details'] = details
    report['cases']['realYouTubeMetadataFacadeWorks'] = bool(details.get('media')) and all(details['media'].values())
    report['cases']['downloadedExpressionsRunWithoutExtensionAPIs'] = details.get('solver', {}).get('ok') is True and details.get('solver', {}).get('apiFree') is True
    if args.reload:
        context_id = extension_context(c, tab, 'eeeepcodjkbicnbekfopineikgggcglh')
        before_hosts = 0
        for _ in range(100):
            before_hosts = c('evaluate', {'tab': tab, 'expression': "document.querySelectorAll('vot-shadow-host').length"})
            if before_hosts > 0: break
            time.sleep(.05)
        old_worker = workers[0]['targetId']
        assert worker('setTimeout(()=>chrome.runtime.reload(),20);true') is True
        try: cdp('Target.detachFromTarget', {'sessionId': session})
        except RuntimeError:
            if any(t['targetId'] == old_worker for t in cdp('Target.getTargets')['targetInfos']): raise
        session = None
        restarted = []
        for _ in range(200):
            targets = cdp('Target.getTargets')['targetInfos']
            restarted = [t for t in targets if t['type'] == 'service_worker' and t.get('browserContextId') == context and t['url'].startswith('chrome-extension://eeeepcodjkbicnbekfopineikgggcglh/') and t['targetId'] != old_worker]
            if len(restarted) == 1: break
            time.sleep(.05)
        if len(restarted) != 1: raise TimeoutError('VOT reload did not create its replacement worker')
        session = cdp('Target.attachToTarget', {'targetId': restarted[0]['targetId'], 'flatten': True})['sessionId']
        after_context = extension_context(c, tab, 'eeeepcodjkbicnbekfopineikgggcglh')
        private_ok = evaluate_isolated(c, tab, after_context, "return await GM.getValue('taiga.reload.absent.synthetic','synthetic-default')==='synthetic-default';")
        booted = False
        for _ in range(100):
            booted = evaluate_isolated(c, tab, after_context, "return globalThis.__VOT_MAIN_BOOT_STATE__?.status==='booted';")
            if booted: break
            time.sleep(.05)
        # Worker replacement and app bootstrap precede asynchronous media/UI release.
        cleanup_started = time.monotonic()
        old_retired = False
        for _ in range(100):
            old_retired = evaluate_isolated(c, tab, context_id, "return globalThis.__VOT_EXT_BRIDGE__instance?.isAlive()===false&&globalThis.__VOT_MAIN_BOOT_STATE__?.status==='idle';") is True
            after_hosts = c('evaluate', {'tab': tab, 'expression': "document.querySelectorAll('vot-shadow-host').length"})
            if old_retired and after_hosts == before_hosts: break
            time.sleep(.05)
        report['cases']['retiredAppReleasedResources'] = old_retired
        report['reloadCleanupWaitSeconds'] = round(time.monotonic() - cleanup_started, 3)
        report['reload'] = {'beforeHosts': before_hosts, 'afterHosts': after_hosts, 'privateStorageWorks': private_ok is True, 'appBooted': booted is True, 'workerReplaced': restarted[0]['targetId'] != old_worker}
        report['cases']['reloadKeepsPrivateBridgeAndAppAlive'] = private_ok is True and booted is True
        report['cases']['reloadDoesNotDuplicateUI'] = before_hosts > 0 and after_hosts == before_hosts
finally:
    if session:
        try: cdp('Target.detachFromTarget', {'sessionId': session})
        except RuntimeError: pass
    if tab:
        try: c('events', {'tab': tab, 'stop': True, 'clear': True})
        except RuntimeError: pass
        c('close', {'tab': tab})
        for _ in range(100):
            if not any(t['id'] == tab for t in c('tabs', {})): break
            time.sleep(.05)
    c('activate', {'tab': selected})
    after = c('tabs', {})
    report['originalIDsURLsOrderPreserved'] = [(t['id'], t['url']) for t in after] == [(t['id'], t['url']) for t in baseline['tabs']]
    report['selectionRestored'] = next(t['id'] for t in after if t['active']) == selected
    report['settingsPreserved'] = c('settings', {}) == baseline['settings']
    report['extensionsPreserved'] = c('extensions', {}) == baseline['extensions']
    args.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))
assert report['cases'] and all(report['cases'].values()), 'Native YouTube isolation or solver regression'
assert all(report[k] for k in ['originalIDsURLsOrderPreserved', 'selectionRestored', 'settingsPreserved', 'extensionsPreserved'])
