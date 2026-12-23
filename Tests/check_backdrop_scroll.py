"""Native Development regression: continuous scrolling must not starve the tab blur."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import time
from urllib.parse import quote

from check_webrtc import native_test_profile
import taiga_mcp as client


def process_cpu(root):
    rows = {}
    for line in subprocess.check_output(['/bin/ps', '-axo', 'pid=,ppid=,time='], text=True).splitlines():
        pid, parent, timer = line.split()
        seconds = 0.0
        for part in timer.split(':'):
            seconds = seconds * 60 + float(part)
        rows[int(pid)] = (int(parent), seconds)
    owned = {root}
    while True:
        more = {pid for pid, row in rows.items() if row[0] in owned}
        if more <= owned:
            return {pid: rows[pid][1] for pid in owned if pid in rows}
        owned |= more


def wait_until(condition, timeout=8):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = condition()
        if result:
            return result
        time.sleep(.05)
    raise TimeoutError('Native backdrop condition did not settle')


def check(c, args):
    info = plistlib.loads((args.app / 'Contents/Info.plist').read_bytes())
    engine = json.loads((args.app / 'Contents/Resources/engine.json').read_text())
    assert info['CFBundleIdentifier'] == 'app.taiga.browser.dev', 'Only the isolated Development app is allowed'
    root = int(subprocess.check_output(['/usr/sbin/lsof', '-t', str(args.app / 'Contents/MacOS/TAIGA')], text=True).splitlines()[0])
    assert c('status', {})['profile'] == 'agent', 'Use the isolated Agent profile'
    baseline = {k: c(k, {}) for k in ['tabs', 'settings', 'extensions']}
    original = next(t['id'] for t in baseline['tabs'] if t['active'])
    owned = []
    report = {'build': info['CFBundleVersion'], 'scope': 'Owned synthetic page; six seconds of repeated 40ms MCP scroll interactions, not a daily-site benchmark'}


    def backdrop():
        return c('geometry', {'diagnostics': True})['toolbarBackdrop']


    try:
        c('settings', {'blurPanels': True})
        html = '''<!doctype html><meta charset="utf-8"><title>TAIGA live blur acceptance</title>
        <style>html{scroll-behavior:auto}body{margin:0;height:24000px;background:repeating-linear-gradient(#ef443e 0 600px,#ef443e 600px,#12cbb8 1200px,#315bdd 1800px,#b74bdb 2400px,#efc63c 3000px);color:white;font:32px system-ui}h1{margin:40px}</style>
        <h1>TAIGA - live page blur</h1><script>window.fixtureReady=true;window.resizeEvents=0;window.initialViewport=[innerWidth,innerHeight,devicePixelRatio];addEventListener('resize',()=>resizeEvents++);</script>'''
        tab = c('open', {'url': 'data:text/html,' + quote(html)})['id']
        owned.append(tab)
        c('window', {'focus': True})
        wait_until(lambda: c('evaluate', {'tab': tab, 'expression': 'window.fixtureReady === true'}))
        try:
            wait_until(lambda: backdrop().get('hasPageImage'))
        except TimeoutError:
            geometry = c('geometry', {'diagnostics': True})
            fixture = next(item for item in c('tabs', {}) if item['id'] == tab)
            report['firstImageFailure'] = {
                'backdrop': geometry['toolbarBackdrop'],
                'fixture': {key: fixture[key] for key in ('active', 'live', 'loading')},
                'window': {key: geometry[key] for key in ('visible', 'appActive', 'key', 'sheet')},
                'mainWindowOccluded': next((item['occluded'] for item in geometry['nativeWindows'] if item['main']), None),
            }
            raise
        first = backdrop()
        before_cpu = process_cpu(root)
        start = time.monotonic()
        samples = []
        while time.monotonic() - start < 6:
            c('evaluate', {'tab': tab, 'expression': 'scrollBy(0,24); scrollY'})
            frame = backdrop()
            samples.append({'seconds': round(time.monotonic() - start, 3), 'captures': frame['captures'],
                            'surfaceCopies': frame.get('surfaceCopies', 0)})
            time.sleep(.04)
        elapsed = time.monotonic() - start
        after_cpu = process_cpu(root)
        during = samples[-1]['captures'] - first['captures']
        report.update(seconds=round(elapsed, 3), acceptedCapturesDuringContinuousScroll=during,
                      acceptedSurfaceCopies=samples[-1]['surfaceCopies'] - first.get('surfaceCopies', 0),
                      samples=samples, familyCPUPercentOfOneCore=round(sum(max(0, seconds - before_cpu[pid]) for pid, seconds in after_cpu.items() if pid in before_cpu) / elapsed * 100, 2))
        viewport = c('evaluate', {'tab': tab, 'expression': '({before:initialViewport,after:[innerWidth,innerHeight,devicePixelRatio],resizes:resizeEvents,scrollY})'})
        report['viewportUnchanged'] = viewport['before'] == viewport['after'] and viewport['resizes'] == 0
        report['pageReallyScrolled'] = viewport['scrollY'] > 1000
        wait_until(lambda: not backdrop()['captureInFlight'])
        # Let the final coalesced frame complete, then measure an input-free interval.
        time.sleep(1.3)
        idle_first = backdrop()['captures']
        time.sleep(1.3)
        idle_last = backdrop()['captures']
        report['idleCaptureCounts'] = [idle_first, idle_last]
        report['noCapturesContinueWhenIdle'] = idle_last == idle_first
        before_reads = backdrop()['attempts']
        until = time.monotonic() + 1.6
        reads = 0
        while time.monotonic() < until:
            reply = c('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
                'expression': 'document.title', 'returnByValue': True, 'throwOnSideEffect': True,
            }})
            assert reply['result']['value'] == 'TAIGA live blur acceptance'
            reads += 1
            time.sleep(.05)
        wait_until(lambda: not backdrop()['capturePending'] and not backdrop()['captureInFlight'])
        report['strictCDPReads'] = reads
        report['strictCDPBackdropAttempts'] = backdrop()['attempts'] - before_reads

        def mcp_read(expression):
            return client.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_evaluate',
                'arguments': {'tab': tab, 'expression': expression, 'readOnly': True}}}, send=c)

        before_reads = backdrop()['attempts']
        reply = mcp_read('document.title')
        assert json.loads(reply['content'][0]['text']) == 'TAIGA live blur acceptance'
        rejected = mcp_read('window.fixtureReady = false')
        ready = mcp_read('window.fixtureReady')
        report['readOnlyRejectedMutation'] = rejected.get('isError') is True and json.loads(ready['content'][0]['text']) is True
        wait_until(lambda: not backdrop()['capturePending'] and not backdrop()['captureInFlight'])
        report['mcpReadOnlyBackdropAttempts'] = backdrop()['attempts'] - before_reads
        c('evaluate', {'tab': tab, 'expression': 'scrollBy(0,24); true'})
        blank = c('open', {'url': 'taiga://newtab'})['id']
        owned.append(blank)
        time.sleep(.5)
        cleared = backdrop()
        report['switchRejectsPreviousPageImage'] = cleared['source'] == 'wallpaper' and not cleared['hasPageImage']
        report['multipleFramesAcceptedBeforeScrollingEnds'] = during >= 4
        report['captureBudgetHonored'] = during <= 13
    finally:
        for tab_id in reversed(owned):
            c('close', {'tab': tab_id})
            wait_until(lambda: all(t['id'] != tab_id for t in c('tabs', {})))
        c('activate', {'tab': original})
        after = c('tabs', {})
        signature = lambda tabs: [(t['id'], t['url'], t.get('pinned')) for t in tabs]
        report['originalTabsURLsPinningOrderPreserved'] = signature(after) == signature(baseline['tabs'])
        report['originalSelectionRestored'] = next(t['id'] for t in after if t['active']) == original
        c('settings', {'blurPanels': baseline['settings']['blurPanels']})
        report['settingsPreserved'] = c('settings', {}) == baseline['settings']
        report['extensionsPreserved'] = c('extensions', {}) == baseline['extensions']
        args.report.write_text(json.dumps(report, indent=2) + '\n')
        args.report.chmod(0o600)
        print(json.dumps({k: v for k, v in report.items() if k != 'samples'}, indent=2))

    assert all(report[k] for k in ['originalTabsURLsPinningOrderPreserved', 'originalSelectionRestored', 'settingsPreserved', 'extensionsPreserved'])
    assert report['pageReallyScrolled'] and report['viewportUnchanged']
    assert report['captureBudgetHonored'], 'Blur captures exceed the requested two-per-second budget'
    assert report['noCapturesContinueWhenIdle'] and report['switchRejectsPreviousPageImage']
    assert report['multipleFramesAcceptedBeforeScrollingEnds'], 'Blur remains frozen during continuous scrolling'
    assert report['strictCDPReads'] > 5 and report['strictCDPBackdropAttempts'] == 0, 'Read-only CDP requests scheduled backdrop captures'
    assert report['readOnlyRejectedMutation'] and report['mcpReadOnlyBackdropAttempts'] == 0, 'Read-only MCP evaluation changed the page or requested a backdrop capture'
    if engine['features'].get('smallBackdropCapture'):
        assert report['acceptedSurfaceCopies'] == report['acceptedCapturesDuringContinuousScroll'], 'Optimized engine fell back to full screenshots'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    with native_test_profile(args.app, foreground=True) as (command, _):
        check(command, args)
