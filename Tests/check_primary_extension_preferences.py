"""Recover startup extension mode without changing a user's disabled extension."""
import argparse
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import time

from check_webrtc import source
from check_extension_storage_merge import package
from prepare_cookie_profile import native_cookie_profile
from taiga_update import write_json
from update_platform import inspect_app,require_stopped


def exercise(app_path):
    app=inspect_app(app_path);require_stopped(app)
    if app.bundle!='app.taiga.browser.dev':
        raise RuntimeError('Use a signed disposable Development bundle')
    def wait(read):
        deadline=time.monotonic()+30
        while time.monotonic()<deadline:
            try:
                value=read()
                if value:return value
            except (OSError,RuntimeError):pass
            time.sleep(.1)
        raise RuntimeError('The owned extension document did not become ready')
    with TemporaryDirectory(prefix='taiga-primary-extension-preferences-') as temporary:
        root=Path(temporary).resolve();data=root/'data';data.mkdir(mode=0o700)
        active=package(root/'active');disabled=package(root/'disabled')
        def manager(command):
            tab=command('open',{'url':'taiga://extensions/'})['id']
            wait(lambda:command('evaluate',{'tab':tab,'expression':'Boolean(globalThis.chrome?.developerPrivate?.getProfileConfiguration)'}))
            return tab
        def mode(command,tab):
            return command('evaluate',{'tab':tab,'expression':'chrome.developerPrivate.getProfileConfiguration().then(x=>({enabled:x.inDeveloperMode,managed:x.isDeveloperModeControlledByPolicy}))'})
        def set_mode(command,tab,enabled):
            return command('evaluate',{'tab':tab,'expression':'chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode:'+json.dumps(enabled)+'}).then(()=>true)'})
        def catalog(command):
            return {row['id']:row for row in command('extensions',{})['extensions']}
        def stored_value(command):
            tab=command('open',{'url':f'chrome-extension://{active}/view.html'})['id']
            wait(lambda:command('evaluate',{'tab':tab,'expression':'document.title==="TAIGA owned extension storage"'}))
            return command('evaluate',{'tab':tab,'expression':'chrome.storage.local.get("ownedSetting").then(x=>x.ownedSetting)'})
        with native_cookie_profile(app,data,'personal') as (command,_restart):
            control=manager(command);assert mode(command,control)=={'enabled':True,'managed':False}
            for identifier,folder in ((active,'active'),(disabled,'disabled')):
                assert command('cdp',{'tab':control,'method':'Extensions.loadUnpacked','params':{'path':str(root/folder)}})['id']==identifier
            assert command('evaluate',{'tab':control,'expression':'chrome.management.setEnabled('+json.dumps(disabled)+',false).then(()=>true)'})
            rows=catalog(command);assert rows[active]['enabled'] and not rows[disabled]['enabled']
            view=command('open',{'url':f'chrome-extension://{active}/view.html'})['id']
            wait(lambda:command('evaluate',{'tab':view,'expression':'document.title==="TAIGA owned extension storage"'}))
            assert command('evaluate',{'tab':view,'expression':'chrome.storage.local.set({ownedSetting:{enabled:true,text:"🌲"}}).then(()=>true)'})
        # Exercise an owned corrupt-MAC guard independently of cross-owner
        # migrations. Encrypted preference hashes also belong to their signed
        # storage owner; copying them to an unrelated key is not a valid update.
        # User disable reasons retain their normal values and individual hashes.
        prefs=data/'Chromium/Default/Secure Preferences';value=json.loads(prefs.read_bytes())
        assert value['extensions']['ui']['developer_mode'] is True
        macs=value['protection']['macs']['extensions']['ui'];assert macs['developer_mode']!='0'*64
        macs['developer_mode']='0'*64;write_json(prefs,value)
        path=data/'Chromium/Local State';value=json.loads(path.read_bytes());value['profile']['last_used']='Default';write_json(path,value)
        with native_cookie_profile(app,data,'personal') as (command,restart):
            control=manager(command);found=mode(command,control)
            assert found=={'enabled':True,'managed':False},'Primary startup left imported extension mode disabled after preference validation'
            rows=catalog(command);assert rows[active]['enabled'] and not rows[disabled]['enabled']
            assert stored_value(command)=={'enabled':True,'text':'🌲'}
            assert set_mode(command,control,False)
            assert mode(command,control)=={'enabled':False,'managed':False},'Startup preparation overrode a later user choice'
            assert set_mode(command,control,True)
            assert not catalog(command)[disabled]['enabled']
            restart();control=manager(command)
            assert mode(command,control)=={'enabled':True,'managed':False}
            rows=catalog(command);assert rows[active]['enabled'] and not rows[disabled]['enabled']
            assert stored_value(command)=={'enabled':True,'text':'🌲'}
            assert command('geometry',{})['keychainUIBlocked']
    return {'build':app.build,'primaryPreferenceResetRecovered':True,
        'enabledExtensionAndStoredValueRetained':True,'userDisabledExtensionRetained':True,
        'laterUserDeveloperModeChoiceRespected':True,'secondColdRestartPassed':True,
        'keychainUIBlocked':True,'cleanNativeShutdownChecked':True,'personalProfileTouched':False}


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('app',type=Path)
    parser.add_argument('--report',type=Path);args=parser.parse_args();result=exercise(args.app)
    if args.report:write_json(args.report,result)
    print(json.dumps(result))
