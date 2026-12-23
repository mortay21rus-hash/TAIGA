"""Exercise browser panels on the built-in display using an isolated Development profile."""
import argparse
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Thread
from time import sleep, time
from uuid import uuid4

from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


def seed(profile):
    rows = []
    for i, (name, size, host) in enumerate([
        ('Путеводитель по Карелии.pdf', 7230125, 'travel.test'),
        ('Северное озеро.jpg', 3915000, 'photos.test'),
        ('Материалы экспедиции.zip', 125723840, 'files.test'),
        ('Расписание маршрутов.xlsx', 49215, 'travel.test'),
        ('Тайга с высоты.mp4', 384921500, 'video.test'),
        ('Очень длинное название для проверки узкого окна и сохранности расширения файла.png',
         1400000, 'long-hostname-for-testing-only.photos.test'),
    ]):
        done = i != 2
        rows.append(dict(id=str(uuid4()), engineID=i + 10, engineSession='fixture',
                         name=name, path=str(profile / name), percent=100 if done else 36,
                         complete=done, cancelled=not done, interrupted=False, paused=False,
                         sourceHost=host, totalBytes=size, receivedBytes=size if done else int(.36 * size),
                         nativeStart=str(int((time() + 11644473600 - 6400 * i) * 1000))))
    (profile / 'downloads-agent.json').write_text(json.dumps(rows))


@contextmanager
def local_file():
    stop = Event()

    class Fixture(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path != '/taiga-fixture.zip':
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header('Content-Type', 'application/octet-stream')
            self.send_header('Content-Disposition', 'attachment; filename="taiga-fixture.zip"')
            self.send_header('Content-Length', str(16 * 1024 * 1024))
            self.end_headers()
            self.wfile.write(bytes(4 * 1024 * 1024))
            stop.wait(45)

    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield f'http://127.0.0.1:{server.server_port}/taiga-fixture.zip'
        finally:
            stop.set()
            server.shutdown()


def check(app, probe, captures, files):
    x, y, width, height = map(float, subprocess.check_output([probe, 'screen']).split())
    assert width >= 1200 and height >= 760
    frame = dict(x=int(x + (width - 1200) / 2), y=int(y + (height - 760) / 2), width=1200, height=760)
    with native_test_profile(app.path, initial_frame=frame, prepare_profile=seed) as (command, restart):
        def window(kind='panel'):
            for w in command('geometry', {'diagnostics': True})['nativeWindows']:
                if not w['visible'] or w['ownedSurface']:
                    continue
                if kind == 'main' and not w['main']:
                    continue
                if kind == 'panel' and (w['main'] or w['class'] != 'NSWindow'):
                    continue
                if kind == 'inspector' and (w['main'] or w['class'] != 'CefNSWindow'):
                    continue
                if kind == 'popover' and 'popover' not in w['class'].lower():
                    continue
                f = w['frame']
                assert x <= f['x'] and f['x'] + f['width'] <= x + width + 1, f
                assert y <= f['y'] and f['y'] + f['height'] <= y + height + 1, f
                return w['number']
            return None

        def invoke(action, *params, kind='main'):
            pid, = executable_owners(app)
            return subprocess.check_output([probe, str(pid), str(wait_for(lambda: window(kind))),
                                            action, *params], timeout=8)

        def controls():
            return json.loads(invoke('controls'))

        def names():
            return {e['name'] for e in controls()}

        springs = set()
        returns = set()

        def check_return(name):
            for _ in range(25):
                report = command('geometry', dict(diagnostics=True))
                if report['reduceMotion']:
                    assert not report['panelReturns']
                    return
                if any(not s['live'] and s['passThrough'] and .04 < s['scale'] < .89
                       for s in report['panelReturns']):
                    returns.add(name)
                    return
                sleep(.009)
            raise AssertionError(('Missing closing spring', name))


        def check_spring(name, kind='popover'):
            number = wait_for(lambda: window(kind))
            for _ in range(18):
                report = command('geometry', dict(diagnostics=True))
                if report['reduceMotion']:
                    assert not report['panelSprings']
                    return
                sample = next((s for s in report['panelSprings'] if s['number'] == number), None)
                if sample and abs(sample['scale'] - 1) > .0001:
                    springs.add(name)
                    return
                sleep(.012)
            raise AssertionError(('Missing presentation spring', name, number))

        def capture(name, kind='popover'):
            wait_for(lambda: window(kind))
            sleep(.6)
            path = captures / (name + '.png')
            subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-a', '-l', str(window(kind)), path],
                           check=True, timeout=8)
            return path

        command('settings', dict(theme='dark', wallpaperSeason='winter', wallpaperPreset='day'))
        command('settings', dict(operation='show', section='general'))
        check_spring('settings', 'panel')
        before = capture('wallpaper-day', 'panel')
        command('settings', dict(wallpaperPreset='silk'))
        assert command('settings', {})['wallpaperPreset'] == 'silk'
        after = capture('wallpaper-silk', 'panel')
        delta = float(subprocess.check_output([probe, 'compare-panels', before, after]))
        assert delta < 2, delta
        command('settings', dict(operation='hide'))
        check_return('settings')
        wait_for(lambda: not window())

        invoke('clock-controls', kind='main')
        check_spring('clock')
        capture('clock-popup', 'popover')
        invoke('clock-controls', kind='main')
        check_return('clock')
        wait_for(lambda: not window('popover'))

        anchors = {}

        def check_popup(section, anchor):
            wait_for(lambda: window('popover'))
            sleep(.35)
            state = command('geometry', {'diagnostics': True})
            assert state['library'] == section and state['libraryAnchor'] == anchor, (section, anchor)
            assert not window() and not state['downloadsWindow']
            popups = [w['frame'] for w in state['nativeWindows'] if w['visible'] and 'popover' in w['class'].lower()]
            assert len(popups) == 1, popups
            rect, parent = popups[0], state['window']
            assert rect['width'] < 500 and rect['height'] < 530, rect
            dx = rect['x'] + rect['width'] / 2 - parent['x']
            assert (dx < parent['width'] / 2) == (anchor == 'rail'), (anchor, rect, parent)
            anchors[anchor + '.' + section] = {'width': rect['width'], 'height': rect['height']}

        def dismissed(name=None):
            if name:
                check_return(name)
            wait_for(lambda: not command('geometry', {})['library'] and not window('popover'))

        def pop(section, anchor):
            invoke('library.' + anchor + '.' + section)
            check_spring(anchor + '.' + section)
            check_popup(section, anchor)

        def narrow():
            command('window', dict(width=760, height=580))
            command('settings', dict(sidebar=True))

        assert len(command('downloads', {})) == 6
        # The toolbar needs white glyphs on blue, but its popover is still light.
        # Compare the same content under both themes so white-on-white text fails.
        snapshots = []
        for theme in ('light', 'solid-blue'):
            command('settings', dict(theme=theme))
            pop('downloads', 'toolbar')
            snapshots.append(capture('downloads-' + theme))
            invoke('library.close')
            dismissed('toolbar.downloads')
        popover_delta = float(subprocess.check_output([probe, 'compare-panels', *snapshots]))
        assert popover_delta < 2, popover_delta
        command('settings', dict(theme='dark'))
        invoke('miniapps.theme')
        check_spring('theme')
        sleep(.55)
        invoke('select-light')
        check_return('theme')
        wait_for(lambda: not window('popover') and command('settings', {})['theme'] == 'light')
        command('settings', dict(theme='dark'))
        pop('downloads', 'toolbar')
        capture('files')

        def visible_popups():
            return [w['number'] for w in command('geometry', dict(diagnostics=True))['nativeWindows']
                    if w['visible'] and 'popover' in w['class'].lower()]

        parent, = visible_popups()
        invoke('downloads.actions')
        wait_for(lambda: len(visible_popups()) == 2)
        sleep(.55)
        invoke('downloads.actions')
        check_return('downloads.actions')
        wait_for(lambda: visible_popups() == [parent])
        assert command('geometry', {})['library'] == 'downloads'
        assert {'downloads.filter.' + key for key in ('current', 'stopped', 'completed', 'all')} <= {
            e['id'] for e in controls()}
        invoke('downloads.filter.stopped')
        capture('files-stopped')
        assert not any(n.startswith('Показать в Finder ') for n in names())
        invoke('downloads.filter.completed')
        invoke('filter-downloads', 'озеро')
        capture('files-search')
        assert [n for n in names() if n.startswith('Показать в Finder ')] == ['Показать в Finder Северное озеро.jpg']
        invoke('filter-downloads', 'неттакогофайла')
        capture('files-empty')
        assert not any(n.startswith('Показать в Finder ') for n in names())
        invoke('filter-downloads', '')
        invoke('downloads.filter.current')
        prefs = command('download_settings', dict(operation='update', directory=str(files), askWhereToSave=False))
        assert not prefs['askWhereToSave'] and Path(prefs['directory']).samefile(files)
        with local_file() as url:
            command('open', dict(url=url))

            def transfer():
                return next((d for d in command('downloads', {}) if d['name'] == 'taiga-fixture.zip'), {})

            wait_for(lambda: transfer().get('percent', 0) > 0)
            dismissed()
            pop('downloads', 'rail')
            invoke('downloads.filter.current')
            capture('files-current')
            invoke('pause')
            wait_for(lambda: transfer().get('paused'))
            capture('files-paused')
            invoke('resume')
            wait_for(lambda: not transfer()['paused'])
            invoke('cancel-download')
            wait_for(lambda: transfer().get('cancelled'))
        invoke('library.close')
        dismissed('rail.downloads')
        narrow()
        pop('downloads', 'toolbar')
        invoke('downloads.filter.all')
        invoke('filter-downloads', 'длинное')
        capture('files-narrow')
        invoke('library.toolbar.downloads')
        dismissed()
        restart()

        command('settings', dict(theme='light', sidebar=False))
        for folder, titles in [('Путешествия', ['Маршруты по Карелии', 'Карта троп']),
                               ('Фотография', ['Северные озёра', 'Альбом за декабрь']),
                               ('Чтение', ['Журнал о природе'])]:
            folder_id = command('bookmarks', dict(operation='create_folder', title=folder))['id']
            for title in titles:
                item = command('bookmarks', dict(operation='add', title=title,
                                                 url=f"https://taiga.test/{len(command('bookmarks', {}))}"))
                command('bookmarks', dict(operation='move', id=item['id'], folderID=folder_id))
        command('bookmarks', dict(operation='show'))
        check_popup('bookmarks', 'rail')
        capture('library')
        invoke('bookmarks.add')
        wait_for(lambda: command('geometry', {'diagnostics': True})['modelSheetOpen'])
        invoke('cancel')
        wait_for(lambda: not command('geometry', {'diagnostics': True})['modelSheetOpen'])
        invoke('filter-bookmarks', 'Карта')
        capture('library-search')
        assert [n for n in names() if n.startswith('Изменить ')] == ['Изменить Карта троп']
        invoke('filter-bookmarks', '')
        invoke('library.close')
        dismissed()
        narrow()
        pop('bookmarks', 'rail')
        capture('library-narrow')
        invoke('library.rail.bookmarks')
        dismissed('rail.bookmarks')
        command('settings', dict(sidebar=False))
        restart()

        command('tasks', dict(operation='show'))
        check_spring('tasks', 'panel')
        sleep(2)
        capture('tasks', 'panel')
        invoke('filter-tasks', 'taiga', kind='panel')
        command('tasks', dict(operation='close'))
        check_return('tasks')
        wait_for(lambda: not window())
        tab = command('open', dict(url='about:blank'))['id']

        def evaluate(expression):
            return command('evaluate', dict(tab=tab, expression=expression))

        wait_for(lambda: evaluate('document.readyState') == 'complete')
        evaluate("""(() => {
            document.body.style.height = '3000px';
            const draft = document.createElement('input');
            draft.value = "keep";
            document.body.append(draft);
            window.scrollTo(0, 400);
            return true;
        })()""")
        wait_for(lambda: evaluate('scrollY') == 400)
        visible = command('geometry', {})['surfaces']
        assert visible
        for section in ('downloads', 'history'):
            # Switch anchors directly. Closing the old popover must not clear the new one.
            for anchor in ('rail', 'toolbar'):
                pop(section, anchor)
                assert command('geometry', {})['surfaces'] == visible
                if section == 'history':
                    capture('history-' + anchor)
                    invoke('filter-history', 'тест')
            invoke('library.toolbar.' + section)
            dismissed('toolbar.' + section)
        assert evaluate('document.querySelector("input").value') == 'keep'
        assert evaluate('scrollY') == 400
        command('miniapps', dict(operation='settings', showRail=False))
        command('history', dict(operation='show'))
        check_popup('history', 'toolbar')
        command('history', dict(operation='hide'))
        dismissed()
        pop('bookmarks', 'toolbar')
        invoke('library.close')
        dismissed('toolbar.bookmarks')
        command('miniapps', dict(operation='settings', showRail=True))
        command('open', dict(url='taiga://newtab'))
        for action in ('overview', 'media', 'translate', 'extensions'):
            invoke(action, kind='main')
            check_spring(action)
            capture(action + '-popup', 'popover')
            invoke(action, kind='main')
            check_return(action)
            wait_for(lambda: not window('popover'))
        for language, title, name in [('ru', 'Расширения', 'TAIGA · Перевод видео'),
                                      ('en', 'Extensions', 'TAIGA · Video translation')]:
            if language == 'en':
                command('settings', dict(operation='show', section='general'))
                invoke('settings.language.en', kind='panel')
                command('settings', dict(operation='hide'))
                restart()
                pop('downloads', 'toolbar')
                assert 'Downloads' in names()
                invoke('library.close')
                dismissed()
            assert any(item['name'] == name for item in command('extensions', {})['extensions'])
            tab = command('open', dict(url='taiga://extensions/'))['id']
            wait_for(lambda: evaluate('document.title') == title + ' · TAIGA')
            card = """document.querySelector('extensions-manager')?.shadowRoot
                      ?.querySelector('extensions-item-list')?.shadowRoot
                      ?.querySelector('extensions-item')?.shadowRoot?.querySelector('#card')"""
            wait_for(lambda: evaluate(f"getComputedStyle({card}).borderRadius") == '20px')
            assert evaluate("getComputedStyle(document.body).getPropertyValue('--taiga-ink').length > 0")
            # navigator.language is a site preference and can survive a UI language change.
            assert evaluate("document.documentElement.lang.split('-')[0]") == language
            detail = evaluate(f"({card}).querySelector('#detailsButton').textContent.trim()")
            assert detail == ('Сведения' if language == 'ru' else 'Details'), detail
            tab = command('open', dict(url='about:blank'))['id']
            wait_for(lambda: evaluate('document.readyState') == 'complete')
            assert not evaluate("getComputedStyle(document.body).getPropertyValue('--taiga-ink')")

            def inspector(action):
                return command('cdp', dict(tab=tab, method='TAIGA.developerTools',
                                           params=dict(operation=action)))

            inspector('show')
            wait_for(lambda: inspector('status')['open'])
            wait_for(lambda: window('inspector'))
            sleep(1)
            capture('inspector-' + language, 'inspector')
            inspector('close')
            wait_for(lambda: not inspector('status')['open'])

        return dict(build=command('status', {})['build'], display='built-in', wallpaperDelta=round(delta, 4),
                    colorPopoverDelta=round(popover_delta, 4),
                    languages=['ru', 'en'], developerTools=True, internalPageTheme=True,
                    clock=True, downloads=True, filters=4, pauseResumeCancel=True, bookmarks=True, narrow=True,
                    tasks=True, history=True, springs=sorted(springs), returns=sorted(returns), anchors=anchors, directAnchorSwitch=True, preservedPage=True,
                    bookmarkEditor=True, overview=True, media=True, translate=True, extensions=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--captures', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp:
        probe = Path(tmp) / 'probe'
        captures = args.captures or Path(tmp) / 'frames'
        captures.mkdir(parents=True, exist_ok=True)
        files = Path(tmp).resolve() / 'files'
        files.mkdir()
        subprocess.run(['xcrun', 'swiftc', Path(__file__).parent / 'fixtures/StartInteraction.swift',
                        '-o', probe], check=True)
        print(json.dumps(check(inspect_app(args.app), probe, captures, files)))
