"""Exercise the rail on the laptop, with a real hidden Chromium page and local favicon changes."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep

from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


HTML = b"""<!doctype html><title>Rail fixture</title><link rel="icon">
<body style="height:300vh"><input id="focus"><script>
const bus = new BroadcastChannel('rail-test');
function badge(count) {
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 32;
    const g = canvas.getContext('2d');
    g.fillStyle = '#226ee8';
    g.fillRect(0,0,32,32);
    if (count) {
        g.fillStyle = '#ff3838';
        g.beginPath(); g.arc(20,12,12,0,Math.PI*2); g.fill();
        g.fillStyle = 'white'; g.font = 'bold 18px system-ui'; g.fillText(String(count),14,18);
    }
    document.querySelector('link').href = canvas.toDataURL();
}
if (location.pathname == '/inbox') {
    badge(0);
    bus.onmessage = event => badge(event.data);
}
</script>"""


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path not in ('/inbox', '/page'):
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(HTML)))
        self.end_headers()
        self.wfile.write(HTML)


def check(app, probe, url, capture):
    x, y, width, height = map(float, subprocess.check_output([probe, 'screen']).split())
    assert width >= 1200 and height >= 760
    frame = dict(x=int(x + (width - 1200) / 2), y=int(y + (height - 760) / 2), width=1200, height=760)
    profile = None

    def seed(folder):
        nonlocal profile
        profile = folder
        apps = [dict(id=f'local-{i}', title=f'Local {i}', url=url + f'/item-{i}') for i in range(10)]
        apps.append(dict(id='inbox', title='Inbox', url=url + '/inbox'))
        (folder / 'miniapps-agent.json').write_text(json.dumps(dict(version=1, apps=apps)))

    with native_test_profile(app.path, initial_frame=frame, prepare_profile=seed) as (command, restart):
        def geometry():
            return command('geometry', dict(diagnostics=True))

        def window(notice=False):
            for w in geometry()['nativeWindows']:
                if not w['visible'] or not (w['class'].endswith('MiniAppNoticePanel') if notice else w['main']):
                    continue
                f = w['frame']
                assert x <= f['x'] and f['x'] + f['width'] <= x + width + 1, f
                assert y <= f['y'] and f['y'] + f['height'] <= y + height + 1, f
                return w

        def press(name='toggleRail', notice=False):
            pid, = executable_owners(app)
            host = wait_for(lambda: window(notice))
            subprocess.run([probe, str(pid), str(host['number']), 'miniapps.' + name], check=True, timeout=8)

        def state():
            return command('miniapps', {})

        tab = command('open', dict(url=url + '/page'))['id']

        def evaluate(expression):
            return command('evaluate', dict(tab=tab, expression=expression))

        wait_for(lambda: evaluate('document.readyState === "complete" && typeof bus === "object"'))
        sidebar = command('settings', {})['sidebar']
        def sample_motion(duration):
            samples = []
            end = monotonic() + duration
            while monotonic() < end:
                g = geometry()
                samples.append((g['railOffsetX'], g['surfaces']))
                sleep(.012)
            return samples

        def check_button(show):
            press()
            samples = sample_motion(.8)
            offsets = [x for x, _ in samples]
            assert state()['showRail'] == show and not window(True)
            assert offsets[-1] == (0 if show else -48), offsets
            if geometry()['reduceMotion']:
                assert len(set(offsets)) == 1
                return
            assert len({x for x in offsets if -48 < x < 0}) >= 2, offsets
            if show:
                assert max(offsets) > 0, offsets
            for offset, surfaces in samples:
                assert len(surfaces) == 1 and abs(surfaces[0]['x'] - frame['x'] - 48 - offset) <= 1, (offset, surfaces)
            print('PASS manual', 'open' if show else 'close', 'and synchronized page edge', min(offsets), max(offsets), flush=True)

        assert state()['showRail']
        check_button(False)
        check_button(True)
        press()
        sleep(.05)
        press()
        sleep(.8)
        assert state()['showRail'] and geometry()['railOffsetX'] == 0
        check_button(False)
        command('miniapps', dict(operation='open', id='inbox'))
        icon = profile / 'miniapp-icons-agent/inbox.png'
        wait_for(icon.exists)
        original = icon.read_bytes()
        sleep(.4)
        assert not state()['railVisible'] and not window(True)
        assert command('settings', {})['sidebar'] == sidebar
        evaluate('document.querySelector("input").focus(); scrollTo(0, 120); true')
        baseline = geometry()
        assert len(baseline['surfaces']) == 1
        viewport = '[innerWidth, innerHeight, scrollY, document.activeElement.id]'
        before = evaluate(viewport)

        def notify(count):
            old = icon.read_bytes()
            evaluate(f'bus.postMessage({count}); true')
            until = monotonic() + 5
            while icon.read_bytes() == old:
                assert monotonic() < until, 'No live favicon from the hidden page'
                sleep(.01)
            return monotonic()

        print('PASS initial favicon, saved visibility and tab position', flush=True)
        first = notify(1)
        offsets = [offset for offset, _ in sample_motion(.75)]
        if not baseline['reduceMotion']:
            assert min(offsets) < -2 and max(offsets) > .1 and abs(offsets[-1]) < .2, offsets
            print(f'PASS spring from {min(offsets):.1f} pt through +{max(offsets):.1f} pt to rest', flush=True)
        else:
            assert all(value == 0 for value in offsets)
        panel = wait_for(lambda: window(True))
        assert panel['parent'] == window()['number'] and not panel['key']
        assert panel['frame']['width'] == 48 and panel['frame']['x'] == frame['x']
        assert state()['railNoticeID'] == 'inbox' and not state()['showRail']
        assert not any(a['visible'] for a in state()['apps'])
        if capture:
            subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-a', '-l', str(window(True)['number']),
                            capture], check=True, timeout=8)
        assert geometry()['surfaces'] == baseline['surfaces'] and evaluate(viewport) == before
        print('PASS dynamic icon from hidden renderer, overlay, viewport and focus', flush=True)
        sleep(2)
        second = notify(2)
        assert window(True)['number'] == panel['number']
        press('manage', notice=True)
        wait_for(lambda: geometry()['modelSheetOpen'] and geometry()['attachedSheetOpen'])
        assert geometry()['reduceMotion'] or geometry()['panelSprings'], 'No spring on the manager sheet'
        sleep(max(0, second + 28 - monotonic()))
        assert monotonic() - first > 30 and window(True) and state()['railVisible']
        wait_for(lambda: not state()['railVisible'] and not window(True))
        duration = monotonic() - second
        assert 29.5 <= duration <= 31.5, duration
        assert geometry()['modelSheetOpen'] and geometry()['attachedSheetOpen']
        press('done')
        wait_for(lambda: not geometry()['attachedSheetOpen'])
        assert not state()['showRail'] and evaluate(viewport) == before
        print(f'PASS timeout reset and automatic dismissal after {duration:.2f} seconds', flush=True)
        notify(0)
        assert icon.read_bytes() == original and not state()['railVisible']
        notify(1)
        wait_for(lambda: window(True))
        sleep(.65)
        press()
        dismissed = [offset for offset, _ in sample_motion(.35)]
        assert geometry()['reduceMotion'] or any(-48 < offset < 0 for offset in dismissed), dismissed
        wait_for(lambda: not state()['railVisible'] and not window(True))
        notify(2)
        sleep(.65)
        press('app.inbox', notice=True)
        wait_for(lambda: state()['showRail'] and not window(True) and state()['apps'][-1]['visible'])
        assert command('settings', {})['sidebar'] == sidebar
        press()
        wait_for(lambda: not state()['showRail'])
        restart()
        assert not state()['railVisible'] and not state()['showRail']
        command('settings', dict(sidebar=True))
        press()
        wait_for(lambda: state()['showRail'])
        assert command('settings', {})['sidebar']
        print('PASS manual dismissal, opening the app, visibility after restart and manual restore')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--capture', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        probe = Path(tmp) / 'probe'
        subprocess.run(['swiftc', Path(__file__).parent / 'fixtures/StartInteraction.swift', '-o', probe], check=True)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            check(inspect_app(args.app), probe, f'http://127.0.0.1:{server.server_port}', args.capture)
        finally:
            server.shutdown()
