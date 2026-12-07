"""Restore cookies when Chrome's last-used profile precedes its CEF context."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import time

from check_webrtc import source
from prepare_cookie_profile import native_cookie_profile
from taiga_update import write_json
from update_platform import inspect_app, require_stopped


def exercise(app_path):
    app = inspect_app(app_path)
    require_stopped(app)
    if app.bundle != 'app.taiga.browser.dev':
        raise RuntimeError('Use a signed disposable Development bundle')

    def blank(command):
        tab = command('open', {'url':'about:blank#owned-primary-cookie-startup'})['id']
        until = time.monotonic() + 25
        while not any(row['id'] == tab and row['live'] and not row['loading']
                      for row in command('tabs', {})):
            if time.monotonic() > until:
                raise RuntimeError('The owned primary document did not load')
            time.sleep(.1)
        return tab

    with TemporaryDirectory(prefix='taiga-primary-session-cookie-') as temporary:
        data = Path(temporary).resolve()
        with native_cookie_profile(app, data, 'personal') as (command, _restart):
            tab = blank(command)
            command('cdp', {'tab':tab, 'method':'Storage.setCookies', 'params':{'cookies':[
                {'name':'owned_primary_session', 'value':'session-fixture',
                 'domain':'owned-primary-cookie.invalid', 'path':'/', 'secure':True, 'httpOnly':True},
                {'name':'owned_primary_persistent', 'value':'persistent-fixture',
                 'domain':'owned-primary-cookie.invalid', 'path':'/', 'secure':True, 'httpOnly':True,
                 'expires':time.time()+86400}]}})
            baseline = [(row['id'],row['url'],row['pinned']) for row in command('tabs', {})]
        profile = data/'Chromium/Default'
        with closing(sqlite3.connect((profile/'Cookies').as_uri()+'?mode=ro', uri=True)) as db:
            assert db.execute('SELECT count(*) FROM cookies WHERE is_persistent=0').fetchone()[0] == 1
        # A real cold profile can omit this default preference. Loading it before
        # CEF registers its explicit persistence setting must not erase cookies.
        for name in ('Preferences','Secure Preferences'):
            path = profile/name
            if path.exists():
                value = json.loads(path.read_bytes())
                value.setdefault('session', {}).pop('restore_on_startup', None)
                write_json(path, value)
        path = data/'Chromium/Local State'
        value = json.loads(path.read_bytes())
        assert 'Default' in value['profile']['info_cache']
        value['profile']['last_used'] = 'Default'
        write_json(path, value)
        with native_cookie_profile(app, data, 'personal') as (command, restart):
            assert [(row['id'],row['url'],row['pinned']) for row in command('tabs', {})] == baseline
            tab = blank(command)

            def check():
                found = {row['name']:row for row in command('cdp', {
                    'tab':tab, 'method':'Storage.getCookies', 'params':{}})['cookies']}
                assert 'owned_primary_persistent' in found, 'The persistent control cookie disappeared'
                assert 'owned_primary_session' in found, 'Primary startup lost the saved session cookie'
                assert found['owned_primary_session']['value'] == 'session-fixture'
                assert found['owned_primary_session']['session'] is True
                assert found['owned_primary_persistent']['value'] == 'persistent-fixture'

            check()
            restart()
            tab = blank(command)
            check()
            assert command('geometry', {})['keychainUIBlocked']
    return {'build':app.build, 'primaryProfileCookieRestored':True,
            'primaryProfileSecondRestartRetained':True, 'nativeTabsNotDuplicated':True,
            'keychainUIBlocked':True, 'cleanNativeShutdownChecked':True, 'personalProfileTouched':False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    result = exercise(args.app)
    if args.report:
        write_json(args.report, result)
    print(json.dumps(result))
