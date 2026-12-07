"""Check cold site decision import through the signed browser's native settings service."""
import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from uuid import uuid4

from check_webrtc import wait_for
from import_site_permissions import merge_site_permissions, profile_preferences
from taiga_update import write_json
from update_platform import executable_owners, inspect_app, running_owner

CATEGORIES = {'media_stream_mic': 'media-stream-mic', 'clipboard': 'clipboard',
              'loopback_network': 'loopback-network'}
MATCH = 'https://permissions.taiga.test'
EXISTING = 'https://blocked.taiga.test'
MISSING = 'https://outside.taiga.test'


@contextmanager
def launched(app, data, suite):
    assert not executable_owners(app)
    subprocess.run(['/usr/bin/open', '-gn', '--env', f'TAIGA_DATA_DIR={data}',
                    '--env', f'TAIGA_DEFAULTS_SUITE={suite}', '-a', str(app.path)], check=True)
    owner = wait_for(lambda: running_owner(app, data))
    try:
        assert owner.status()['profile'] == 'personal'
        yield owner.control.command
    finally:
        assert owner.control.command('quit', {})['requested']
        wait_for(lambda: not executable_owners(app))


@contextmanager
def settings(command):
    initial = [(row['id'], row['active']) for row in command('tabs', {})]
    tab = command('open', {'url': 'chrome://settings/content', 'background': True})['id']
    try:
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression':
                 'location.origin === "chrome://settings" && document.readyState === "complete"'}))
        yield tab
    finally:
        command('close', {'tab': tab})
        wait_for(lambda: [(row['id'], row['active']) for row in command('tabs', {})] == initial)


def decisions(command, tab, origin, kinds):
    # The same read-only WebUI message populates the per-origin settings page.
    expression = f'''(async () => {{
      const {{sendWithPromise}} = await import('chrome://resources/js/cr.js');
      const rows = await sendWithPromise('getOriginPermissions', {json.dumps(origin)}, {json.dumps(kinds)});
      return rows.map(row => ({{setting: row.setting, source: row.source}}));
    }})()'''
    result = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
        'expression': expression, 'awaitPromise': True, 'returnByValue': True, 'userGesture': False}})
    assert 'exceptionDetails' not in result
    return result['result']['value']


def check(app, root):
    data, source, backup = (root / name for name in ('profile', 'source.json', 'before.json'))
    suite = 'app.taiga.qa.site-permissions.' + uuid4().hex
    try:
        with launched(app, data, suite):
            pass
        with profile_preferences(data, 'personal') as destination:
            native = json.loads(destination.read_bytes())
            exceptions = native.setdefault('profile', {}).setdefault('content_settings', {}).setdefault('exceptions', {})
            exceptions['media_stream_mic'] = {f'{EXISTING}:443,*': {'setting': 2}}
            write_json(destination, native)
        write_json(source, {'profile': {'content_settings': {'exceptions': {
            category: {f'{MATCH}:443,*': {'setting': 1}, f'{EXISTING}:443,*': {'setting': 1}}
            if category == 'media_stream_mic' else {f'{MATCH}:443,*': {'setting': 1}}
            for category in CATEGORIES
        }}}})

        with launched(app, data, suite) as command, settings(command) as tab:
            before = decisions(command, tab, MATCH, list(CATEGORIES.values()))
            assert all(value['setting'] == 'ask' for value in before), before
            assert decisions(command, tab, EXISTING, ['media-stream-mic'])[0]['setting'] == 'block'

        with profile_preferences(data, 'personal') as destination:
            prior = destination.read_bytes()
            preview = merge_site_permissions(source, destination)
            assert sum(row['add'] for row in preview.values()) == 3
            assert preview['media_stream_mic']['keepDifferent'] == 1
            assert merge_site_permissions(source, destination, backup=backup) == preview
            assert backup.read_bytes() == prior

        for restart in range(2):
            with launched(app, data, suite) as command, settings(command) as tab:
                imported = decisions(command, tab, MATCH, list(CATEGORIES.values()))
                assert all(value['setting'] == 'allow' and value['source'] == 'preference'
                           for value in imported), imported
                assert decisions(command, tab, EXISTING, ['media-stream-mic'])[0]['setting'] == 'block'
                assert all(value['setting'] == 'ask'
                           for value in decisions(command, tab, MISSING, list(CATEGORIES.values())))
                assert command('geometry', {})['keychainUIBlocked']

        with profile_preferences(data, 'personal') as destination:
            repeat = merge_site_permissions(source, destination)
            assert sum(row['add'] for row in repeat.values()) == 0
        return {'build': app.build, 'nativeAllow': 3, 'existingBlockPreserved': True,
                'unlistedSiteStillAsks': True, 'persistedAcrossRestart': True, 'repeatAdds': 0}
    finally:
        subprocess.run(['/usr/bin/defaults', 'delete', suite], capture_output=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    app = inspect_app(args.app)
    assert app.bundle == 'app.taiga.browser.dev'
    with TemporaryDirectory(prefix='taiga-permissions-import-') as directory:
        report = check(app, Path(directory).resolve())
    if args.report:
        write_json(args.report, report)
    print(json.dumps(report))


if __name__ == '__main__':
    main()
