#!/usr/bin/env python3
"""Prepare encrypted cookies with the destination's signed native owner."""
from contextlib import closing, contextmanager
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import sqlite3
import subprocess
from tempfile import TemporaryDirectory
import time
from uuid import uuid4

from cookie_transfer import prepare as merge_cookies, merge_records, records, verify_records
from prepare_site_storage import cookie_files, cookie_snapshot, validate_cookie_receipt
import site_storage_transaction as site
import taiga_update as update
from merge_quota_storage import synchronize, require_closed


def clone_cookie_data(app, baseline_data, profile, destination):
    """Copy encrypted committed rows, without opening the original saved sites."""
    baseline_data = Path(baseline_data).resolve(strict=True)
    destination = Path(destination)
    if destination.exists() or destination.is_symlink():
        raise RuntimeError('Use a new ordinary cookie preparation destination')
    destination = destination.resolve()
    if update.paths_overlap(baseline_data, destination):
        raise RuntimeError('Keep the cookie clone separate from the original profile')
    update.private_dir(destination.parent)
    site.require_storage_owner(baseline_data, app)
    original = site.profile_directory(baseline_data, profile)
    with TemporaryDirectory(prefix='.taiga-cookie-clone-', dir=destination.parent) as temporary:
        # SQLite can update a read-only WAL database's shared-memory sidecar.
        # Open only a byte-for-byte private copy, including committed WAL rows.
        data = Path(temporary)/'data';data.mkdir(mode=0o700)
        update.copy(baseline_data/'storage-version.json', data/'storage-version.json')
        native = data/'Chromium'/('Default' if profile == 'personal' else profile)
        native.mkdir(mode=0o700, parents=True)
        with (cookie_snapshot(original) as snapshot,
              closing(sqlite3.connect(snapshot.as_uri()+'?mode=ro', uri=True)) as source,
              closing(sqlite3.connect(native/'Cookies')) as target):
            source.backup(target)
        (native/'Cookies').chmod(0o600)
        site.validate_cookies(native/'Cookies')
        state = baseline_data/'Chromium/Local State'
        if state.exists():
            site.require_regular_tree(state)
            update.copy(state, data/'Chromium/Local State')
        update.write_json(native/'Preferences', {
            'profile':{'exit_type':'Crashed','exited_cleanly':False},'session':{'restore_on_startup':1}})
        for name in sorted(site.mac.PROFILES):
            tab = uuid4().hex
            update.write_json(data/f'session-{name}.json', {
                'tabs':[{'id':tab,'url':'about:blank#taiga-cookie-preparation',
                         'title':'Cookie preparation','pinned':False}], 'selected':tab})
        (data/'.instance.lock').touch(mode=0o600)
        synchronize(data)
        data.rename(destination)
        update.sync_dir(destination.parent)


@contextmanager
def native_cookie_profile(app, data, profile):
    """Launch only our child, with disposable preferences and blank saved pages."""
    info=plistlib.loads((app.path/'Contents/Info.plist').read_bytes())
    if app.bundle!='app.taiga.browser.dev' and info.get('TAIGAIsolatedAppKitVersion')!=1:
        raise RuntimeError('Native personal maintenance requires isolated AppKit support')
    suite = 'app.taiga.qa.cookies.'+uuid4().hex
    process = owner = None

    def wait(read, seconds=40):
        deadline = time.monotonic()+seconds
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError('The private native cookie process exited before verification')
            try:
                value=read()
                if value:return value
            except (OSError,RuntimeError):
                pass
            time.sleep(.1)
        raise RuntimeError('The private native cookie process did not become ready')

    def launch():
        nonlocal process,owner
        site.mac.require_stopped(app)
        process = subprocess.Popen([str(app.executable),
            '--proxy-server=http://127.0.0.1:9','--proxy-bypass-list=<-loopback>',
            '--host-resolver-rules=MAP * ~NOTFOUND'], cwd=data,
            env={**os.environ,'TAIGA_DATA_DIR':str(data),'TAIGA_DEFAULTS_SUITE':suite},
            stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        owner = wait(lambda:site.mac.running_owner(app,data))
        if owner.pid != process.pid:
            raise RuntimeError('The private native cookie owner is not the launched process')
        command = owner.control.command
        wait(lambda:command('extensions',{}).get('available'))
        if owner.status()['profile'] != profile:
            command('profile',{'profile':profile})
        wait(lambda:owner.status()['profile']==profile and command('extensions',{}).get('available'))
        if command('geometry',{}).get('keychainUIBlocked') is not True:
            raise RuntimeError('Native cookie preparation requires blocked Keychain interaction')

    def stop():
        nonlocal owner
        if owner is not None and process.poll() is None:
            owner.check();owner.control.command('quit',{})
        if process is not None:
            code = process.wait(timeout=40)
            if code != 0:raise RuntimeError('The private native cookie process did not exit cleanly')
        owner = None
        log=data/'Chromium/engine.log'
        if log.exists() and b':FATAL:' in log.read_bytes():
            raise RuntimeError('The private native cookie process reported a fatal native error')

    def restart():
        stop();launch()

    try:
        launch()
        yield lambda action,params:owner.control.command(action,params),restart
        stop()
    finally:
        if process is not None and process.poll() is None:
            # This is the exact child we launched, never an inferred user PID.
            process.terminate()
            try:process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill();process.wait(timeout=5)
        subprocess.run(['defaults','delete',suite],capture_output=True,timeout=10)


def prepare(app_path, source_profile, baseline_data, profile, source_records, destination, expected_source_files=None):
    app = site.mac.inspect_app(app_path)
    site.session.require_session_engine(app)
    source = Path(source_profile).resolve(strict=True)
    baseline_data = Path(baseline_data).resolve(strict=True)
    baseline = site.profile_directory(baseline_data,profile)
    destination=Path(destination)
    if destination.exists() or destination.is_symlink():
        raise RuntimeError('Use a new private native cookie result')
    destination=destination.resolve()
    update.private_dir(destination.parent)
    if (update.paths_overlap(source,baseline_data)
            or any(update.paths_overlap(destination,path) for path in (source,baseline_data,app.path))
            or app.bundle=='app.taiga.browser.agent' and profile!='agent'):
        raise RuntimeError('Use separate cookie source, baseline, result and application')
    # Complete bounded validation precedes the first native process or write.
    records(source_records,time.time())
    with (update.exclusive(baseline_data/'.update.lock',create=True),
          update.exclusive(baseline_data/'.instance.lock')):
        site.mac.require_stopped(app)
        update.require_clear_marker(baseline_data)
        site.require_storage_owner(baseline_data,app)
        require_closed(source);require_closed(baseline)
        source_files=cookie_files(source);baseline_files=cookie_files(baseline)
        if expected_source_files is not None and source_files != expected_source_files:
            raise RuntimeError('The native source export no longer matches its original files')
        before=update.profile_hash(baseline_data,update.VOLATILE)
        with TemporaryDirectory(prefix='.taiga-native-cookies-',dir=destination.parent) as temporary:
            result=Path(temporary)/'result';result.mkdir(mode=0o700)
            data=result/'data'
            clone_cookie_data(app,baseline_data,profile,data)
            with native_cookie_profile(app,data,profile) as (command,restart):
                def blank_tab():
                    tab=command('open',{'url':'about:blank#taiga-cookie-preparation'})['id']
                    deadline=time.monotonic()+30
                    while time.monotonic()<deadline:
                        if any(row['id']==tab and row['live'] and not row['loading'] for row in command('tabs',{})):
                            return tab
                        time.sleep(.1)
                    raise RuntimeError('The private cookie control page did not become ready')
                tab=blank_tab()
                def cdp(method):
                    return command('cdp',{'tab':tab,'method':method,'params':{}})
                previous=cdp('Storage.getCookies')['cookies']
                _,expected=merge_records(source_records,previous,time.time())
                proof=merge_cookies(command,tab,source_records)
                restart()
                tab=blank_tab()
                verify_records(expected,cdp('Storage.getCookies')['cookies'],time.time())
            receipt={'version':1,'application':app.identity(),'profile':profile,
                     'sourceCookieFiles':source_files,'baselineCookieFiles':baseline_files,
                     'cookieDatabaseFiles':cookie_files(site.profile_directory(data,profile)),
                     'nativeReadback':proof}
            validate_cookie_receipt(app,source,baseline,data,profile,receipt)
            if (before!=update.profile_hash(baseline_data,update.VOLATILE)
                    or site.mac.inspect_app(app.path)!=app):
                raise RuntimeError('The original destination or signed application changed')
            update.write_json(result/'receipt.json',receipt)
            synchronize(result);result.rename(destination);update.sync_dir(destination.parent)
    return {'sourceCookies':proof['sourceCookies'],'retainedDestinationOnly':proof['retainedDestinationOnly'],
            'cookies':proof['cookies'],'nativeColdReadback':True,'originalBaselineUnchanged':True,
            'keychainUIBlocked':True,'personalInstallationPerformed':False}


def read_yandex_cookies(source_app, source_profile):
    """Let the official signed source read only an encrypted disposable copy."""
    source_app=Path(source_app)
    if source_app.is_symlink() or source_app.suffix!='.app':
        raise RuntimeError('Use the official installed source browser')
    source_app=source_app.resolve(strict=True)
    info=plistlib.loads((source_app/'Contents/Info.plist').read_bytes())
    if (info.get('CFBundleIdentifier')!='ru.yandex.desktop.yandex-browser'
            or info.get('CFBundleExecutable')!='Yandex'
            # The installed official bundle carries Finder metadata, which the
            # optional strict resource check rejects. Verify all signed code and
            # resource seals plus its Apple-anchored vendor requirement, without
            # changing those attributes or the original app. TAIGA still uses
            # inspect_app's separate deep/strict verification.
            or subprocess.run(['/usr/bin/codesign','--verify','--deep',
                              '-R=anchor apple generic and identifier "ru.yandex.desktop.yandex-browser" and '
                              '(certificate leaf[subject.OU] = "ZGH7X9AJBC" or certificate leaf[subject.OU] = "477EAT77S3")',str(source_app)],
                              capture_output=True,timeout=45).returncode):
        raise RuntimeError('The official source browser identity could not be verified')
    binary=source_app/'Contents/MacOS/Yandex'
    if site.mac.lsof_pids('-Fp',str(binary)):
        raise RuntimeError('Close the original source browser before native export')
    source=Path(source_profile).resolve(strict=True)
    state=source.parent/'Local State'
    site.require_regular_tree(state)
    require_closed(source)
    original_state=update.file_hash(state)
    original_files=cookie_files(source)
    node=shutil.which('node')
    if not node:
        raise RuntimeError('The existing local Node maintenance runtime is unavailable')
    with (TemporaryDirectory(prefix='taiga-native-source-cookies-') as temporary,
          cookie_snapshot(source) as snapshot):
        root=Path(temporary);native=root/'Default';native.mkdir(mode=0o700)
        update.copy(state,root/'Local State')
        with (closing(sqlite3.connect(snapshot.as_uri()+'?mode=ro',uri=True)) as origin,
              closing(sqlite3.connect(native/'Cookies')) as target):
            origin.backup(target)
        (native/'Cookies').chmod(0o600)
        update.write_json(native/'Preferences', {
            'profile':{'exit_type':'Crashed','exited_cleanly':False},'session':{'restore_on_startup':1}})
        exported=subprocess.run([node,str(Path(__file__).with_name('read_yandex_cookies.cjs')),str(binary),str(root)],
                                capture_output=True,timeout=35)
        if exported.returncode or not 0<len(exported.stdout)<=16*1024*1024:
            raise RuntimeError('The private native source export failed')
        result=json.loads(exported.stdout)
        if (not isinstance(result,dict) or set(result)!={'cookies','version'}
                or not isinstance(result['version'],str) or len(result['version'])>128):
            raise RuntimeError('The private native source export was invalid')
        records(result['cookies'],time.time())
    if original_state!=update.file_hash(state) or original_files!=cookie_files(source):
        raise RuntimeError('The original source state changed during export')
    return {**result,'sourceCookieFiles':original_files}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('app','source-app','source-profile','baseline-data','destination'):
        parser.add_argument('--'+name,type=Path,required=True)
    parser.add_argument('--profile',choices=sorted(site.mac.PROFILES),required=True)
    args=parser.parse_args()
    exported=read_yandex_cookies(args.source_app,args.source_profile)
    result=prepare(args.app,args.source_profile,args.baseline_data,args.profile,exported['cookies'],args.destination,
                   expected_source_files=exported['sourceCookieFiles'])
    print(json.dumps({**result,'sourceBrowser':exported['version']}))


if __name__=='__main__':
    try:
        main()
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError):
        raise SystemExit('Native cookie preparation failed; private records were not logged') from None
