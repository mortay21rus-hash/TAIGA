"""Restore primary-profile Session Storage before the first script on cold startup."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
import time
from unittest.mock import patch

from check_webrtc import source
from check_session_storage import Fixture
from prepare_cookie_profile import native_cookie_profile
from update_platform import inspect_app,require_stopped
from taiga_update import write_json


def exercise(app_path):
    app=inspect_app(app_path);require_stopped(app)
    if app.bundle!='app.taiga.browser.dev':
        raise RuntimeError('Use a signed disposable Development bundle')
    real_popen=subprocess.Popen
    def local_only(arguments,*args,**kwargs):
        if arguments[0]==str(app.executable):
            arguments=[value for value in arguments if not value.startswith((
                '--proxy-server=','--proxy-bypass-list=','--host-resolver-rules='))]
            arguments.extend(['--no-proxy-server',
                '--host-resolver-rules=MAP 127.0.0.1 127.0.0.1, MAP localhost 127.0.0.1, MAP * ~NOTFOUND'])
            assert not any(value.startswith(('--restore-last-session','--profile-directory=',
                '--no-startup-window','--disable-features=ClearSessionStorageDiskStateOnStartup'))
                for value in arguments)
        return real_popen(arguments,*args,**kwargs)
    def wait(read):
        deadline=time.monotonic()+30
        while time.monotonic()<deadline:
            try:
                value=read()
                if value:return value
            except (OSError,RuntimeError):pass
            time.sleep(.1)
        raise RuntimeError('The owned primary session document did not become ready')
    with TemporaryDirectory(prefix='taiga-primary-session-storage-') as temporary:
        data=Path(temporary).resolve()
        with ThreadingHTTPServer(('127.0.0.1',0),Fixture) as server:
            Thread(target=server.serve_forever,daemon=True).start()
            try:
                url=f'http://127.0.0.1:{server.server_port}/'
                with patch.object(subprocess,'Popen',side_effect=local_only):
                    with native_cookie_profile(app,data,'personal') as (command,_restart):
                        command('settings',{'autoTranslate':False})
                        tab=command('open',{'url':url})['id']
                        wait(lambda:command('evaluate',{'tab':tab,'expression':'document.title==="TAIGA session storage"'}))
                        assert command('evaluate',{'tab':tab,'expression':'sessionStorage.setItem("owned-fixture","primary-fixture");true'})
                        baseline=[(row['id'],row['url'],row['pinned']) for row in command('tabs',{})]
                    profile=data/'Chromium/Default'
                    for name in ('Preferences','Secure Preferences'):
                        path=profile/name
                        if path.exists():
                            value=json.loads(path.read_bytes())
                            value.setdefault('session',{}).pop('restore_on_startup',None)
                            write_json(path,value)
                    path=data/'Chromium/Local State';value=json.loads(path.read_bytes())
                    assert 'Default' in value['profile']['info_cache']
                    value['profile']['last_used']='Default';write_json(path,value)
                    with native_cookie_profile(app,data,'personal') as (command,restart):
                        def verify():
                            assert [(row['id'],row['url'],row['pinned']) for row in command('tabs',{})]==baseline
                            wait(lambda:command('evaluate',{'tab':tab,'expression':'document.title==="TAIGA session storage"'}))
                            actual=command('evaluate',{'tab':tab,'expression':'window.initialValue'})
                            assert actual=='primary-fixture','Primary startup lost Session Storage before the first script'
                            assert command('evaluate',{'tab':tab,'expression':'sessionStorage.getItem("owned-fixture")'})=='primary-fixture'
                            assert command('geometry',{})['keychainUIBlocked']
                        verify();restart();verify()
            finally:server.shutdown()
    return {'build':app.build,'primaryFirstScriptStorageRestored':True,
        'primarySecondColdStorageRetained':True,'nativeTabsNotDuplicated':True,
        'explicitStartupOverride':False,'keychainUIBlocked':True,
        'cleanNativeShutdownChecked':True,'personalProfileTouched':False}


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('app',type=Path)
    parser.add_argument('--report',type=Path);args=parser.parse_args()
    result=exercise(args.app)
    if args.report:write_json(args.report,result)
    print(json.dumps(result))
