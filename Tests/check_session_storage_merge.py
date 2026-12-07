"""Native first-script acceptance for a prepared per-tab Session Storage merge."""
import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import hashlib
import json
import shutil
import subprocess
from unittest.mock import patch
from uuid import uuid4
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

from check_session_storage import Fixture
from check_webrtc import native_test_profile,wait_for
from merge_local_storage import snapshot
from merge_service_workers import database_rows
from merge_session_storage import analyze,merge
from test_session_storage_bindings import command,integer,string,favicon_cache
from taiga_update import write_json
import taiga_update as update
import site_storage_transaction as site


def snss(tabs,spaces):
    result=b'SNSS'+integer(102)+command(9,integer(10)+integer(0))
    for index,tab in enumerate(tabs):
        ident=11+index
        body=integer(ident)+integer(0)+string(tab['url'])+string(tab['title'],True)+string('')+integer(0)+integer(0)
        association=integer(ident)+string(spaces[index])
        result+=(command(0,integer(10)+integer(ident))+command(2,integer(ident)+integer(index))
                 +command(6,integer(len(body))+body)+command(7,integer(ident)+integer(0))
                 +command(12,integer(ident)+bytes([int(tab['pinned']),0,0,0]))
                 +command(19,integer(len(association))+association))
    return result+command(255,b'')


def cleanup_transactions(app,root,profiles):
    for journal in (root/'backups').glob('*/journal.json'):
        record=json.loads(journal.read_text());identifier=record['id']
        stage=app.parent/('.taiga-update-'+identifier)
        if stage.exists():shutil.rmtree(stage)
        for name in record.get('retainedProfiles',[]):
            path=Path(name)
            assert profiles and path.name.startswith('.taiga-profile-'+identifier+'-') and path.parent==profiles[0].parent
            if path.exists():shutil.rmtree(path)


def exercise(app,tool,exporter,report,transactional=False):
    flags=('--no-proxy-server','--host-resolver-rules=MAP 127.0.0.1 127.0.0.1, MAP localhost 127.0.0.1, MAP * ~NOTFOUND')
    with TemporaryDirectory(prefix='taiga-native-session-merge-') as temporary,ThreadingHTTPServer(('127.0.0.1',0),Fixture) as server,ExitStack() as cleanup:
        root=Path(temporary).resolve();destination_profile=[];cleanup.callback(cleanup_transactions,app,root,destination_profile)
        (root/'source-copy').mkdir(mode=0o700);Thread(target=server.serve_forever,daemon=True).start()
        origin=f'http://127.0.0.1:{server.server_port}'
        source_profile=[];source_rows=[];source_spaces=[]
        def evaluate(c,tab,expression):return c('evaluate',{'tab':tab,'expression':expression})
        def ready(c,tab):wait_for(lambda:evaluate(c,tab,'document.title==="TAIGA session storage" && window.frameReady'))
        def seed(c,tab,value):
            evaluate(c,tab,'sessionStorage.setItem("owned-fixture",'+json.dumps(value)+');true')
            assert evaluate(c,tab,'seedFrame('+json.dumps(value+'-frame')+')')
        def values(c,tab):
            ready(c,tab)
            return evaluate(c,tab,'[window.initialValue,window.frameInitial]')
        with native_test_profile(app,flags,prepare_profile=source_profile.append) as (c,restart):
            source_ids=[]
            for label in ('source-a','source-b'):
                tab=c('open',{'url':origin+'/frames?tab='+label})['id'];ready(c,tab);seed(c,tab,label);source_ids.append(tab)
            c('cdp',{'tab':source_ids[0],'method':'Runtime.evaluate','params':{
                'expression':'window.open('+json.dumps(origin+'/frames?tab=clone')+',"_blank","width=440,height=500");true',
                'userGesture':True,'returnByValue':True}})
            clone=wait_for(lambda:next((r['id'] for r in c('tabs',{}) if 'tab=clone' in r['url']),None))
            c('tabs',{'operation':'pin','tab':clone,'pinned':True});source_ids.append(clone)
            assert values(c,clone)==['source-a','source-a-frame']
            def capture():
                profile=source_profile[0]/'Chromium/agent'
                prefs=json.loads((profile/'Preferences').read_text())['taiga']['session_storage_tabs']
                source_spaces.extend(prefs[tab] for tab in source_ids)
                saved=json.loads((source_profile[0]/'session-agent.json').read_text())['tabs']
                source_rows.extend(next(row for row in saved if row['id']==tab) for tab in source_ids)
                snapshot(profile/'Session Storage',root/'source-copy/Session Storage')
            restart(before_launch=capture)
        source_index=analyze(database_rows(tool,root/'source-copy/Session Storage'))
        assert source_index.namespaces[source_spaces[0]]==source_index.namespaces[source_spaces[2]], 'Source fixture did not retain a native shallow clone'
        source_session=root/'source-session.snss';source_session.write_bytes(snss(source_rows,source_spaces));source_session.chmod(0o600)
        icons=root/'source-copy/Favicons';favicon_cache(icons,addresses=[row['url'] for row in source_rows])
        identity='/owned/session-transfer/Sessions/Session_1'
        prefix='session-import-'+hashlib.sha256(identity.encode()).hexdigest()+'-'
        imported_ids=[prefix+str(11+i) for i in range(3)]
        preparation={};journals=[]
        suite='app.taiga.qa.session-transaction.'+uuid4().hex
        def defaults_export(_bundle,path):subprocess.run(['defaults','export',suite,str(path)],check=True,capture_output=True)
        def defaults_import(_bundle,path):subprocess.run(['defaults','import',suite,str(path)],check=True,capture_output=True)
        with native_test_profile(app,flags,prepare_profile=destination_profile.append,defaults_suite=suite) as (c,restart):
            target=c('open',{'url':origin+'/frames?tab=target'})['id'];ready(c,target);seed(c,target,'target')
            assert c('cdp',{'tab':target,'method':'Network.setCookie','params':{'url':origin,'name':'owned_session_transaction','value':'target-cookie','httpOnly':True,'expires':2000000000}})['success']
            def install_owned_preparation():
                data=destination_profile[0];profile=data/'Chromium/agent'
                transfer=root/('transfer-'+uuid4().hex)
                preparation.update(merge(tool,root/'source-copy/Session Storage',profile/'Session Storage',source_session,identity,exporter,profile/'Preferences',transfer,favicon_cache=icons))
                if transactional:
                    prepared=root/('prepared-'+uuid4().hex);update.copy_profile(data,prepared)
                    (prepared/'.instance.lock').touch(mode=0o600)
                    package=root/('package-'+uuid4().hex)
                    with patch.object(update.mac,'data_directory',return_value=data),patch.object(update.mac,'export_defaults',side_effect=defaults_export),patch.object(update.mac,'import_defaults',side_effect=defaults_import):
                        site.prepare(app,prepared,'agent',package,session_transfer=transfer)
                        journals.append(site.install(app,package,root/'backups'))
                else:
                    saved=json.loads((data/'session-agent.json').read_text())
                    imported=json.loads((transfer/'Imported Session.json').read_text())
                    assert {row['id'] for row in imported['tabs']}==set(imported_ids)
                    saved['tabs'].extend(imported['tabs'])
                    (profile/'Session Storage').rename(profile/'Session Storage.before-owned-merge')
                    (transfer/'Session Storage').rename(profile/'Session Storage')
                    write_json(profile/'Preferences',json.loads((transfer/'Preferences').read_text()))
                    write_json(data/'session-agent.json',saved)
            def verify_journal(journal):
                with patch.object(update.mac,'data_directory',return_value=destination_profile[0]):return update.verify(journal)
            restart(before_launch=install_owned_preparation)
            saved=json.loads((destination_profile[0]/'session-agent.json').read_text())
            assert all(row.get('favicon') for row in saved['tabs'] if row['id'] in imported_ids)
            assert preparation['importedFaviconTabs']==3
            assert values(c,target)==['target','target-frame']
            expected=[['source-a','source-a-frame'],['source-b','source-b-frame'],['source-a','source-a-frame']]
            for ident,wanted in zip(imported_ids,expected):assert values(c,ident)==wanted
            if transactional:assert verify_journal(journals[0])['phase']=='verified'
            seed(c,imported_ids[2],'changed-clone')
            # Reload both frames to observe actual storage after the clone write,
            # rather than trusting a cached pre-mutation initialValue variable.
            c('navigate',{'tab':imported_ids[0],'url':origin+'/frames?tab=recheck-parent'})
            assert values(c,imported_ids[0])==['source-a','source-a-frame']
            assert values(c,target)==['target','target-frame']
            restart()
            for ident,wanted in zip([target,*imported_ids],[['target','target-frame'],*expected[:2],['changed-clone','changed-clone-frame']]):
                assert values(c,ident)==wanted
            transaction_cases={}
            if transactional:
                data=destination_profile[0]
                def rollback():
                    with patch.object(update.mac,'data_directory',return_value=data),patch.object(update.mac,'export_defaults',side_effect=defaults_export),patch.object(update.mac,'import_defaults',side_effect=defaults_import):
                        journals.append(site.rollback(journals[0],root/'backups'))
                restart(before_launch=rollback)
                assert values(c,target)==['target','target-frame']
                assert not set(imported_ids)&{row['id'] for row in c('tabs',{})}
                assert verify_journal(journals[-1])['phase']=='verified'
                transaction_cases.update(normalInstall=True,rollback=True)
                for interrupted_name in ('Chromium','session-agent.json'):
                    def interrupt_install():
                        data=destination_profile[0];profile=data/'Chromium/agent'
                        transfer=root/('interrupt-transfer-'+uuid4().hex)
                        merge(tool,root/'source-copy/Session Storage',profile/'Session Storage',source_session,identity,exporter,profile/'Preferences',transfer,favicon_cache=icons)
                        prepared=root/('interrupt-prepared-'+uuid4().hex);update.copy_profile(data,prepared)
                        (prepared/'.instance.lock').touch(mode=0o600)
                        package=root/('interrupt-package-'+uuid4().hex);rename=Path.rename
                        def interrupt(path,destination):
                            if path.name==interrupted_name and path.parent.name=='incoming':raise KeyboardInterrupt
                            return rename(path,destination)
                        with patch.object(update.mac,'data_directory',return_value=data),patch.object(update.mac,'export_defaults',side_effect=defaults_export),patch.object(update.mac,'import_defaults',side_effect=defaults_import):
                            site.prepare(app,prepared,'agent',package,session_transfer=transfer)
                            try:
                                with patch.object(Path,'rename',interrupt):site.install(app,package,root/'backups')
                            except KeyboardInterrupt:
                                marker=(data/'.instance.lock').read_text().strip();assert len(marker)==32
                                journal=root/'backups'/marker/'journal.json';update.recover(journal);journals.append(journal)
                            else:raise AssertionError('Owned interruption did not fire')
                    restart(before_launch=interrupt_install)
                    assert values(c,target)==['target','target-frame']
                    assert not set(imported_ids)&{row['id'] for row in c('tabs',{})}
                    assert verify_journal(journals[-1])['phase']=='recovered_verified'
                    transaction_cases[interrupted_name+'Recovery']=True
                cookies=c('cdp',{'tab':target,'method':'Storage.getCookies'})['cookies']
                assert next(row for row in cookies if row['name']=='owned_session_transaction')['value']=='target-cookie'
                transaction_cases['encryptedCookiePreserved']=True
            proof={'build':c('status',{})['build'],'sourceShallowCloneVerified':True,
                'firstScriptTopAndFrameDataRestored':True,'destinationTabPreserved':True,
                'cloneWritesIsolated':True,'secondColdRestart':True,'cleanShutdownChecked':True,
                'personalProfilesTouched':False,'preparation':preparation,'transaction':transaction_cases,
                'cachedFaviconTabsBeforeFirstLoad':3}
        if report:write_json(report,proof)
        print(json.dumps(proof))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,required=True)
    parser.add_argument('--tool',type=Path,required=True)
    parser.add_argument('--bindings-tool',type=Path,required=True)
    parser.add_argument('--report',type=Path)
    parser.add_argument('--transaction',action='store_true')
    args=parser.parse_args()
    exercise(args.app.resolve(),args.tool.resolve(),args.bindings_tool.resolve(),args.report,args.transaction)
