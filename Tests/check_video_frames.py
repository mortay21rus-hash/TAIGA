"""Check video-translation controls in owned documents and embedded frames."""
import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep
from urllib.parse import urlsplit

from check_media_playback import FixtureServer
from check_webrtc import native_test_profile

OVERLAY = '''<script>
const host = document.createElement("vot-shadow-host");
const shadow = host.attachShadow({mode: "open"});
shadow.innerHTML = '<div class="vot-segmented-button" data-status="ready" data-loading="false">' +
  '<button class="vot-translate-button" aria-label="Перевести видео">Translate</button>' +
  '<button aria-label="Меню">Menu</button></div>';
document.body.append(host);
const control = shadow.querySelector(".vot-segmented-button");
const translate = shadow.querySelector(".vot-translate-button");
const report = action => fetch("/event?" + location.search.slice(1) + "=" + action);
translate.addEventListener("pointerup", () => {
  control.dataset.status = "success";
  translate.setAttribute("aria-label", "Живые голоса");
  report("translate");
});
shadow.querySelector('[aria-label="Меню"]').addEventListener("pointerup", () => report("menu"));
</script>'''

SHADOW_OVERLAY = OVERLAY.replace('document.body.append(host);', '''
const portal = document.createElement("vot-shadow-host");
portal.attachShadow({mode: "open"}).innerHTML = "<div>Settings portal</div>";
document.body.append(portal);
const player = document.createElement("section");
document.body.append(player);
const controls = document.createElement("section");
player.attachShadow({mode: "open"}).append(controls);
controls.attachShadow({mode: "open"}).append(host);
''')

MULTIPLE_PLAYERS = '''<script>
for (const [id, top] of [["first", "150vh"], ["second", "20px"]]) {
  const player = document.createElement("section");
  player.id = id;
  player.style.cssText = "position:absolute;top:" + top + ";width:480px;height:270px";
  document.body.append(player);
  const scope = player.attachShadow({mode: "open"});
  scope.innerHTML = '<video muted loop preload="auto" src="/video.mp4" width="480" height="270"></video><vot-shadow-host style="position:absolute;inset:0"></vot-shadow-host>';
  const overlay = scope.querySelector("vot-shadow-host").attachShadow({mode: "open"});
  overlay.innerHTML = '<div class="vot-segmented-button" data-status="ready">' +
    '<button class="vot-translate-button" aria-label="' + id + '">Translate</button>' +
    '<button aria-label="Меню">Menu</button></div>';
  const send = action => fetch("/event?" + id + "=" + action);
  overlay.querySelector('[aria-label="Меню"]').addEventListener("pointerup", () => send("menu"));
  overlay.querySelector(".vot-translate-button").addEventListener("pointerup", () => send("translate"));
}
document.getElementById("second").shadowRoot.querySelector("video").play();
</script>'''

def player(name, width=300, height=168):
    return OVERLAY.replace(
        'document.body.append(host);',
        f'''const player = document.createElement("section");
player.innerHTML = '<video muted loop preload="auto" src="/video.mp4" width="{width}" height="{height}" aria-label="{name}"></video>';
player.append(host);
document.body.append(player);''',
    ).replace('aria-label="Перевести видео"', f'aria-label="{name}"')


class Fixture(FixtureServer):
    def do_GET(self):
        url = urlsplit(self.path)
        port = self.server.server_port
        if url.path == '/video.mp4':
            return super().do_GET()
        if url.path == '/event':
            self.server.actions.append(url.query)
            self.send_response(204)
            self.end_headers()
            return
        pages = {
            '/overlay': OVERLAY,
            '/shadow-overlay': SHADOW_OVERLAY,
            '/same': '<iframe src="/overlay?same"></iframe>',
            '/cross': f'<iframe src="http://localhost:{port}/overlay?cross"></iframe>',
            '/nested': f'<iframe src="http://localhost:{port}/inside"></iframe>',
            '/inside': f'<iframe src="http://127.0.0.1:{port}/overlay?nested"></iframe>',
            '/cross-shadow': f'<iframe src="http://localhost:{port}/shadow-overlay?cross-shadow"></iframe>',
            '/multiple': MULTIPLE_PLAYERS,
            '/competing': ('<div style="float:left">' + player('Outer recording') + '</div>'
                           f'<iframe id="embedded" width="340" height="210" src="http://localhost:{port}/video?embedded"></iframe>'
                           f'<iframe style="position:absolute;top:160vh" width="340" height="210" src="http://localhost:{port}/hidden?hidden"></iframe>'),
            '/video': player('Embedded recording'),
            '/hidden': player('Offscreen recording', width=320, height=180),
            '/empty': '<p>No video controls in this tab.</p>',
        }
        if url.path not in pages:
            self.send_error(404)
            return
        body = ('<!doctype html><meta charset="utf-8"><title>TAIGA video frame fixture</title><body>'
                + pages[url.path]).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def wait(condition, timeout=12):
    until = monotonic() + timeout
    while monotonic() < until:
        try:
            if result := condition():
                return result
        except RuntimeError:
            pass
        sleep(.12)
    return None


def check(command, server):
    url = f'http://127.0.0.1:{server.server_port}'
    report = {'build': int(command('status', {})['build']), 'cases': {}}

    def open_tab(route):
        tab = command('open', {'url': url + route})['id']
        assert wait(lambda: command('evaluate', {'tab': tab, 'expression': 'document.title'})
                    == 'TAIGA video frame fixture')
        return tab

    def control(tab, operation):
        return command('video_translation', {'tab': tab, 'operation': operation})

    direct = {'root': '/overlay?root', 'shadow': '/shadow-overlay?shadow'}
    for kind in ('root', 'same', 'cross', 'nested', 'shadow', 'cross-shadow'):
        tab = open_tab(direct.get(kind, '/' + kind))
        ready = wait(lambda: control(tab, 'status'))
        if not ready:
            report['cases'][kind] = 'unavailable'
            continue
        assert ready['phase'] == 'ready'
        assert control(tab, 'menu')['phase'] == 'ready'
        translated = control(tab, 'translate')
        assert translated['phase'] == 'translated' and translated['liveVoice'] is True
        assert wait(lambda: all(server.actions.count(kind + '=' + action) == 1
                                for action in ('translate', 'menu')))
        report['cases'][kind] = 'passed'

    multiple = open_tab('/multiple')
    assert wait(lambda: control(multiple, 'status')['message'] == 'second'), 'Selected the offscreen player'
    assert control(multiple, 'menu')['message'] == 'second'
    assert wait(lambda: server.actions.count('second=menu') == 1)
    assert 'first=menu' not in server.actions
    command('evaluate', {'tab': multiple, 'expression': '''
      (async () => {
        document.getElementById("second").shadowRoot.querySelector("video").pause();
        await document.getElementById("first").shadowRoot.querySelector("video").play();
        return true;
      })()
    '''})
    assert control(multiple, 'translate')['message'] == 'second', 'Preferred offscreen playback to the visible player'
    assert wait(lambda: server.actions.count('second=translate') == 1)
    assert 'first=translate' not in server.actions
    report['cases']['multiple'] = 'passed'

    competing = open_tab('/competing?outer')

    def media(operation, **fields):
        return command('cdp', {'tab': competing, 'method': 'TAIGA.media',
                               'params': {'operation': operation, **fields}})

    def players():
        return {item['title']: item for item in media('list') if item['tab'] == competing and item['video']}

    names = {'Outer recording', 'Embedded recording', 'Offscreen recording'}
    assert wait(lambda: names <= players().keys())
    listing = players()
    assert all(listing[name]['translationAvailable'] for name in names)
    outer = listing['Outer recording']['id']
    embedded = listing['Embedded recording']['id']
    media('play', mediaID=embedded)
    media('play', mediaID=listing['Offscreen recording']['id'])
    assert wait(lambda: players()['Embedded recording']['currentTime'] > .25)
    assert control(competing, 'status')['message'] == 'Embedded recording'
    control(competing, 'menu')
    assert wait(lambda: server.actions.count('embedded=menu') == 1)
    assert 'outer=menu' not in server.actions and 'hidden=menu' not in server.actions

    exact = command('cdp', {'method': 'TAIGA.videoTranslation',
                            'params': {'operation': 'translate', 'mediaID': outer}})
    assert exact['phase'] == 'translated'
    assert wait(lambda: server.actions.count('outer=translate') == 1)
    assert 'embedded=translate' not in server.actions and 'hidden=translate' not in server.actions

    command('evaluate', {'tab': competing, 'expression':
                          "document.getElementById('embedded').src += '-replacement'; true"})
    assert wait(lambda: players().get('Embedded recording', {}).get('id') not in (None, embedded))
    try:
        command('cdp', {'method': 'TAIGA.videoTranslation',
                        'params': {'operation': 'translate', 'mediaID': embedded}})
    except RuntimeError:
        assert 'embedded-replacement=translate' not in server.actions
    else:
        raise AssertionError('Translation from an expired player ID reached the new document')
    report['cases']['competingFramesAndExactPlayer'] = 'passed'

    empty = open_tab('/empty')
    before = list(server.actions)
    try:
        control(empty, 'translate')
    except RuntimeError:
        report['unrelatedTabsUntouched'] = server.actions == before
    else:
        report['unrelatedTabsUntouched'] = False
    assert report['unrelatedTabsUntouched'], report
    assert all(result == 'passed' for result in report['cases'].values()), report
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    ffmpeg = shutil.which('ffmpeg')
    if not ffmpeg:
        parser.error('ffmpeg is required for the owned video fixture')
    with TemporaryDirectory(prefix='taiga-video-translation-') as temporary:
        clip = Path(temporary) / 'video.mp4'
        subprocess.run([ffmpeg, '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=24',
                        '-t', '3', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', str(clip)], check=True)
        handler = partial(Fixture, files={'/video.mp4': ('video/mp4', clip.read_bytes())})
        with ThreadingHTTPServer(('127.0.0.1', 0), handler) as server:
            server.actions = []
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                with native_test_profile(args.app, foreground=True) as (command, _):
                    result = check(command, server)
            finally:
                server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))


if __name__ == '__main__':
    main()
