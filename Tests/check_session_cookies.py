"""Preserve session cookies when a restored profile resets native startup preferences."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import time

from check_webrtc import native_test_profile
import taiga_update as update


def exercise(app,force_restore=False):
    profiles=[]
    flags=('--proxy-server=http://127.0.0.1:9','--proxy-bypass-list=<-loopback>',
           '--host-resolver-rules=MAP * ~NOTFOUND')+(('--restore-last-session',) if force_restore else ())
    with native_test_profile(app,flags,prepare_profile=profiles.append) as (command,restart):
        root,=profiles
        def blank():
            tab=command('open',{'url':'about:blank#owned-session-cookie-restore'})['id']
            deadline=time.monotonic()+30
            while time.monotonic()<deadline:
                if any(r['id']==tab and r['live'] and not r['loading'] for r in command('tabs',{})):return tab
                time.sleep(.1)
            raise RuntimeError('The owned cookie control page did not load')
        tab=blank()
        def cdp(method,params=None):return command('cdp',{'tab':tab,'method':method,'params':params or {}})
        cdp('Storage.setCookies',{'cookies':[
            {'name':'taiga_owned_session','value':'session-fixture','domain':'owned-session-cookie.invalid','path':'/',
             'secure':True,'httpOnly':True},
            {'name':'taiga_owned_persistent','value':'persistent-fixture','domain':'owned-session-cookie.invalid','path':'/',
             'secure':True,'httpOnly':True,'expires':time.time()+86400}]})
        baseline=[(r['id'],r['url'],r['pinned']) for r in command('tabs',{})]
        def reset_native_startup():
            native=root/'Chromium/agent'
            with closing(sqlite3.connect((native/'Cookies').as_uri()+'?mode=ro',uri=True)) as db:
                assert db.execute('SELECT count(*) FROM cookies WHERE is_persistent=0').fetchone()[0]==1
            for name in ('Preferences','Secure Preferences'):
                p=native/name
                if p.exists():
                    data=json.loads(p.read_bytes());data.setdefault('session',{})['restore_on_startup']=5
                    update.write_json(p,data)
        restart(before_launch=reset_native_startup)
        assert [(r['id'],r['url'],r['pinned']) for r in command('tabs',{})]==baseline, 'Native session restoration created duplicate tabs'
        tab=blank()
        def check():
            rows={r['name']:r for r in cdp('Storage.getCookies')['cookies']}
            assert 'taiga_owned_session' in rows, 'A saved session cookie was lost after the startup preference reset'
            assert rows['taiga_owned_session']['value']=='session-fixture' and rows['taiga_owned_session']['session']
            assert rows['taiga_owned_persistent']['value']=='persistent-fixture' and not rows['taiga_owned_persistent']['session']
        check();restart();tab=blank();check()
        assert command('geometry',{})['keychainUIBlocked']
        return {'build':command('status',{})['build'],'startupPreferenceResetSessionCookieRetained':True,
                'secondNormalRestartSessionCookieRetained':True,'persistentCookieRetained':True,
                'nativeTabsNotDuplicated':True,'keychainUIBlocked':True,'personalProfileTouched':False,
                'explicitTestRestoreSwitch':force_restore}


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('app',type=Path)
    parser.add_argument('--force-restore',action='store_true');parser.add_argument('--report',type=Path)
    args=parser.parse_args();result=exercise(args.app,args.force_restore)
    if args.report:update.write_json(args.report,result)
    print(json.dumps(result))
