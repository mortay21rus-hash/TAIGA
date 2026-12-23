"""Verify the settings window in isolated Development on the built-in display."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from time import sleep

from check_webrtc import native_test_profile, wait_for
from update_platform import executable_owners, inspect_app


PAGES = {
    'general': 'Основные', 'appearance': 'Внешний вид', 'tabs': 'Вкладки и память',
    'search': 'Поиск', 'sites': 'Настройки сайтов', 'privacy': 'Приватность и пароли',
    'downloads': 'Загрузки', 'translation': 'Языки и перевод', 'extensions': 'Расширения',
    'data': 'Данные браузера', 'developer': 'Разработка', 'agent': 'Нейросети', 'about': 'О TAIGA',
}


def check(app, probe, captures):
    x, y, width, height = map(float, subprocess.check_output([probe, 'screen']).split())
    assert width >= 1200 and height >= 760, 'Requires the built-in display at 1200 x 760 or larger'
    frame = dict(x=int(x + (width - 1200) / 2), y=int(y + (height - 760) / 2), width=1200, height=760)
    with native_test_profile(app.path, initial_frame=frame) as (command, restart):
        def window():
            windows = command('geometry', {'diagnostics': True})['nativeWindows']
            for w in windows:
                if w['visible'] and not w['main'] and not w['ownedSurface'] and w['class'] == 'NSWindow':
                    f = w['frame']
                    assert x <= f['x'] and f['x'] + f['width'] <= x + width
                    assert y <= f['y'] and f['y'] + f['height'] <= y + height + 1
                    return w['number']
            return None

        def invoke(action, *params):
            pid, = executable_owners(app)
            return subprocess.check_output([probe, str(pid), str(window()), action, *params], timeout=8)

        def controls():
            return {e['id']: e for e in json.loads(invoke('controls')) if e['id'].startswith('settings.')}

        def active(page):
            return controls().get('settings.title', {}).get('name') == PAGES[page]

        def capture(name):
            if captures:
                captures.mkdir(parents=True, exist_ok=True)
                sleep(.4)
                subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-a', '-l', str(window()),
                                captures / (name + '.png')], check=True, timeout=8)

        command('settings', dict(theme='dark', wallpaperSeason='winter', wallpaperPreset='day'))
        command('settings', dict(operation='show', section='general'))
        wait_for(window)
        capture('general')
        initial = controls()
        assert {k.removeprefix('settings.page.') for k in initial if k.startswith('settings.page.')} == PAGES.keys()
        assert active('general'), initial.get('settings.title')
        for page in list(PAGES)[1:]:
            invoke('settings.page.' + page)
            wait_for(lambda: active(page))
            capture(page)
            if page in ('downloads', 'translation'):
                expected = {'settings.downloads.prompt', 'settings.downloads.pdf'} if page == 'downloads' else {
                    'settings.translation.languages'}
                wait_for(lambda: expected.issubset(controls()))
        invoke('settings.sidebar')
        wait_for(lambda: 'settings.search' not in controls())
        capture('collapsed')
        invoke('settings.sidebar')
        wait_for(lambda: 'settings.search' in controls())
        sleep(.3)
        invoke('filter-settings', 'стекло часы')
        wait_for(lambda: active('appearance'))
        assert sum(k.startswith('settings.page.') for k in controls()) == 1
        capture('filtered')
        invoke('filter-settings', 'тестнесуществующегораздела')
        wait_for(lambda: not any(k.startswith('settings.page.') for k in controls()))
        capture('empty')
        command('settings', dict(operation='show', section='appearance'))
        wait_for(lambda: active('appearance'))
        assert 'settings.page.general' in controls()
        for theme in ('light', 'system', 'dark'):
            invoke('settings.theme.' + theme)
            wait_for(lambda: command('settings', {})['theme'] == theme)
            if theme == 'light':
                capture('light')
        styles = ('pastel', 'bright', 'solid', 'contrast')
        hues = ('blue', 'turquoise', 'green', 'yellow', 'orange', 'coral', 'purple')
        choices = {'settings.theme.' + style + '-' + hue for style in styles for hue in hues}
        before = command('settings', {})
        invoke('settings.theme.palette')
        wait_for(lambda: choices <= controls().keys())
        invoke('settings.theme.solid-blue')
        assert command('settings', {}) == before
        invoke('settings.theme.cancel')
        wait_for(lambda: 'settings.theme.save' not in controls())
        assert command('settings', {}) == before
        sleep(.35)
        invoke('settings.theme.choose')
        wait_for(lambda: choices <= controls().keys())
        invoke('settings.theme.contrast-purple')
        invoke('settings.theme.save')
        wait_for(lambda: command('settings', {})['theme'] == 'contrast-purple')
        wait_for(lambda: 'settings.theme.save' not in controls())
        assert command('settings', {}) == {**before, 'theme': 'contrast-purple'}
        sleep(.35)
        invoke('settings.theme.dark')
        wait_for(lambda: command('settings', {})['theme'] == 'dark')
        invoke('spring')
        wait_for(lambda: command('settings', {})['wallpaperSeason'] == 'spring')
        invoke('auto')
        wait_for(lambda: command('settings', {})['wallpaperPreset'] == 'automatic')
        invoke('choose-silk')
        wait_for(lambda: command('settings', {})['wallpaperPreset'] == 'silk')
        capture('silk')
        invoke('compact-settings')
        capture('narrow')
        for page in ('general', 'privacy'):
            invoke('settings.page.' + page)
            wait_for(lambda: active(page))
            capture('narrow-' + page)
        command('settings', dict(operation='hide'))
        wait_for(lambda: window() is None)
        restart()
        settings = command('settings', {})
        assert settings['wallpaperPreset'] == 'silk' and settings['theme'] == 'dark'
        assert settings['wallpaperSeason'] == 'spring'
        return dict(build=command('status', {})['build'], pages=len(PAGES), themes=3, colorSchemes=len(choices), cancelPreview=True, search=True,
                    collapsed=True, directRoute=True, persisted=True, narrow=True, engineControls=True,
                    display='built-in')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--captures', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp:
        probe = Path(tmp) / 'probe'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).parent / 'fixtures/StartInteraction.swift',
                        '-o', probe], check=True)
        print(json.dumps(check(inspect_app(args.app), probe, args.captures)))
