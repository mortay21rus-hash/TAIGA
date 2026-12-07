"""Hidden native windows release real frame buffers without losing live documents.

Regression: the fifteen native page windows each retain a VizBufferQueue after
hiding. Calibrate queue backing count with one visible page, then require the
same bounded allocation after visiting fifteen pages. No exact-RAM threshold.
"""
import argparse
import base64
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import subprocess
from threading import Thread
import time

from window_compositor_fixture import Fixture, exercise
from check_translation_switch import until
from check_webrtc import native_test_profile


FEATURES = 'NotifyCompositorOfWindowVisibilityOnMacOs,VizBufferQueueDiscardOnVisibilityChange'


def capture(c, active, operation, path=None):
    def cdp(method, params=None):
        return c('cdp', {'tab': active, 'method': method, 'params': params or {}})
    c('events', {'tab': active, 'start': True, 'clear': True})
    cdp('Tracing.start', {'transferMode': 'ReturnAsStream', 'streamFormat': 'json',
        'traceConfig': {'recordMode': 'recordUntilFull', 'traceBufferSizeInKb': 65536,
            'includedCategories': ['cc', 'benchmark', 'disabled-by-default-memory-infra'],
            'excludedCategories': ['*'], 'enableSampling': False, 'enableSystrace': False,
            'memoryDumpConfig': {'triggers': []}}})
    try:
        operation()
        dumped = cdp('Tracing.requestMemoryDump', {'deterministic': False, 'levelOfDetail': 'detailed'})
        assert dumped['success']
    finally:
        cdp('Tracing.end')
    events = []

    def complete():
        events.extend(c('events', {'tab': active, 'clear': True}))
        return any(e['method'] == 'Tracing.tracingComplete' for e in events)

    until(complete, 'Owned native resource trace did not complete')
    done = next(e['params'] for e in events if e['method'] == 'Tracing.tracingComplete')
    assert not done['dataLossOccurred']
    handle, data = done['stream'], bytearray()
    try:
        for _ in range(1536):
            part = cdp('IO.read', {'handle': handle, 'size': 65536})
            data.extend(base64.b64decode(part['data']) if part.get('base64Encoded') else part['data'].encode())
            assert len(data) < 96 * 1024 * 1024
            if part['eof']:
                break
        else:
            raise AssertionError('Owned resource stream did not terminate')
    finally:
        cdp('IO.close', {'handle': handle})
        c('events', {'tab': active, 'stop': True, 'clear': True})
    if path:
        path.write_bytes(data)
        path.chmod(0o600)
    records = json.loads(data)['traceEvents']
    frame_eviction_dumps = [e for e in records
                            if 'frame_evictor' in e.get('args', {}).get('dumps', {}).get('allocators', {})]
    assert len(frame_eviction_dumps) == 1
    eviction = frame_eviction_dumps[0]
    cache = eviction['args']['dumps']['allocators']['frame_evictor']['attrs']
    gpu_dumps = [e.get('args', {}).get('dumps', {}).get('allocators', {}) for e in records
                 if 'gpu/shared_images' in e.get('args', {}).get('dumps', {}).get('allocators', {})]
    assert len(gpu_dumps) == 1
    queues = [v for k, v in gpu_dumps[0].items() if k.startswith('gpu/shared_images/')
              and k.count('/') == 4 and v.get('attrs', {}).get('debug label', {}).get('value') == 'VizBufferQueue']
    # A visible page can be fully delegated to Core Animation with no root
    # queue after discarded buffers. Pixel checks below prove it still renders.
    spans = [e for e in records if e.get('pid') == eviction['pid']
             and e.get('name') == 'LayerTreeHostImpl::SetVisible' and e.get('ph') in ['b', 'B', 'X']]
    tracks = {json.dumps([e.get('id'), e.get('id2'), e.get('scope'),
                         e.get('args', {}).get('LayerTreeHostImpl')], sort_keys=True) for e in spans}
    return {'queueBackingCount': len(queues),
            'queueLogicalBytes': sum(int(v['attrs']['size']['value'], 16) for v in queues),
            'browserVisibilityTracks': len(tracks), 'traceBytes': len(data),
            'savedFrames': {name: int(cache[name]['value'], 16)
                            for name in ('locked_frames', 'unlocked_frames')}}


def check(c, origin, trace_directory):
    def cdp(tab, method, params=None):
        return c('cdp', {'tab': tab, 'method': method, 'params': params or {}})

    c('settings', {'autoTranslate': False, 'sleepMinutes': 0})
    c('window', {'width': 1360, 'height': 860, 'focus': True})
    baseline = c('open', {'url': origin + '/page/calibration'})['id']
    time.sleep(3)
    for row in c('tabs', {}):
        if row['id'] != baseline:
            c('close', {'tab': row['id']})
    until(lambda: cdp(baseline, 'Runtime.evaluate', {'expression': 'document.readyState',
        'returnByValue': True})['result'].get('value') == 'complete', 'Calibration page did not load')
    one = capture(c, baseline, lambda: time.sleep(.5),
                  trace_directory / 'one-visible.json' if trace_directory else None)

    core = exercise(c, origin)
    assert core['documentsPreserved'] and core['visibilityPreserved']
    rows = c('tabs', {})
    owned = [r['id'] for r in rows if r['url'].startswith(origin + '/page/')]
    assert len(owned) == 15 and len(rows) == 15
    active = next(r['id'] for r in rows if r['active'])

    def snapshot():
        values = {}
        for tab in owned:
            read = cdp(tab, 'Runtime.evaluate', {'returnByValue': True, 'expression': '''({token:qaToken,
                history:history.state,scroll:scrollY,width:innerWidth,height:innerHeight,
                draft:document.querySelector('textarea').value,events:qaEvents})'''})
            assert 'exceptionDetails' not in read
            value = read['result']['value']
            value['loader'] = cdp(tab, 'Page.getFrameTree')['frameTree']['frame']['loaderId']
            values[tab] = value
        return values

    before = snapshot()

    def switches():
        for _ in range(2):
            for tab in owned:
                c('activate', {'tab': tab})
                time.sleep(.12)
        time.sleep(1)

    fifteen = capture(c, active, switches,
                      trace_directory / 'fifteen-visited.json' if trace_directory else None)
    after = snapshot()
    foreground_tab = next(r['id'] for r in c('tabs', {}) if r['active'])
    background_tab = next(t for t in owned if t != foreground_tab)
    ffmpeg = shutil.which('ffmpeg')
    assert ffmpeg, 'Native codec acceptance requires ffmpeg for owned screenshot pixel checks'

    def screenshot_pixel(tab):
        encoded = c('screenshot', {'tab': tab})['data']
        rgb = subprocess.run([ffmpeg, '-v', 'error', '-i', 'pipe:0', '-vf',
            'crop=1:1:iw/2:ih/2', '-frames:v', '1', '-pix_fmt', 'rgb24', '-f', 'rawvideo', 'pipe:1'],
            input=base64.b64decode(encoded, validate=True), capture_output=True, timeout=20, check=True).stdout
        assert len(rgb) == 3
        return list(rgb)

    def color(tab, value):
        changed = cdp(tab, 'Runtime.evaluate', {'expression':
            'document.body.style.background=' + json.dumps(value) + ';true', 'returnByValue': True})
        assert 'exceptionDetails' not in changed

    # Compare against a visible-page calibration, not raw CSS sRGB numbers:
    # macOS screenshots can carry the display's wide-gamut encoding.
    color(foreground_tab, 'rgb(17,123,201)')
    blue_reference = screenshot_pixel(foreground_tab)
    assert blue_reference[2] > max(blue_reference[:2]) + 40
    color(foreground_tab, 'rgb(201,31,43)')
    red_reference = screenshot_pixel(foreground_tab)
    assert red_reference[0] > max(red_reference[1:]) + 40
    color(background_tab, 'rgb(17,123,201)')
    hidden_pixel = screenshot_pixel(background_tab)
    assert next(r['id'] for r in c('tabs', {}) if r['active']) == foreground_tab
    c('activate', {'tab': background_tab})
    visible_pixel = screenshot_pixel(background_tab)
    assert snapshot() == after
    geometry = c('geometry', {})
    report = {'build': int(c('status', {})['build']), 'oneVisibleWindow': one,
              'fifteenVisitedWindows': fifteen, 'documentsExact': before == after,
              'visibleNativeSurfaces': len(geometry['surfaces']),
              'modalFree': not geometry['sheet'] and not geometry['modalWindow'],
              'keychainUIBlocked': geometry['keychainUIBlocked'], 'onlyOwnedPages': True,
              'newPrivacyGrants': False, 'uniqueRAMClaimed': False,
              'backgroundScreenshotPixel': hidden_pixel, 'selectedScreenshotPixel': visible_pixel,
              'blueReferencePixel': blue_reference, 'foregroundRedReferencePixel': red_reference,
              'freshBackgroundScreenshotWithoutActivation': all(abs(a-b) <= 3 for a,b in zip(hidden_pixel,blue_reference)),
              'selectedPageRendersAfterEviction': all(abs(a-b) <= 3 for a,b in zip(visible_pixel,blue_reference)),
              'onlyVisibleWindowQueuesRetained': fifteen['queueBackingCount'] <= one['queueBackingCount'] + 1,
              'nativeCompositorsResume': fifteen['browserVisibilityTracks'] >= 14}
    print(json.dumps(report), flush=True)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--trace-directory', type=Path)
    parser.add_argument('--enable-native-eviction', action='store_true')
    args = parser.parse_args()
    if args.trace_directory:
        args.trace_directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    flags = ['--enable-features=' + FEATURES] if args.enable_native_eviction else []
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, flags, foreground=True) as (c, _):
                report = check(c, f'http://127.0.0.1:{server.server_port}', args.trace_directory)
        finally:
            server.shutdown()
    report.update(cleanNativeExit=True, launchArguments=flags)
    args.report.write_text(json.dumps(report, indent=2) + '\n')
    assert report['documentsExact'] and report['visibleNativeSurfaces'] == 1
    assert report['modalFree'] and report['keychainUIBlocked']
    assert report['freshBackgroundScreenshotWithoutActivation'] and report['selectedPageRendersAfterEviction']
    assert report['onlyVisibleWindowQueuesRetained'], 'Hidden native windows retain VizBufferQueue allocations'
    assert report['nativeCompositorsResume'], 'Hidden native window compositors remain permanently visible'


if __name__ == '__main__':
    main()
