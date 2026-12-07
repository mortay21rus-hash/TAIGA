"""A disposable native launch must not save geometry into the normal app domain."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
from tempfile import TemporaryDirectory
import time

from check_webrtc import native_test_profile
from update_platform import inspect_app,require_stopped


def domain(bundle):
    result=subprocess.run(['defaults','export',bundle,'-'],capture_output=True,timeout=10)
    if result.returncode:
        if b'does not exist' in result.stderr:return None
        raise RuntimeError('Could not read the isolated app preferences domain')
    return plistlib.loads(result.stdout)


def exercise(app_path):
    app=inspect_app(app_path)
    if app.bundle!='app.taiga.browser.dev':
        raise RuntimeError('Run this regression only with a stopped Development app')
    require_stopped(app)
    before=domain(app.bundle)
    changed=[]
    try:
        with native_test_profile(app.path) as (command,restart):
            frame=command('geometry',{})['window']
            command('window',{'x':frame['x']+23,'y':frame['y']+17,
                              'width':1037 if frame['width']!=1037 else 1083,'height':683})
            restart()
            assert command('geometry',{})['keychainUIBlocked']
        time.sleep(.5)
        after=domain(app.bundle)
        changed=sorted(key for key in set(before or {})|set(after or {})
                       if (before or {}).get(key)!=(after or {}).get(key))
        report={'build':app.build,'normalPreferencesUnchanged':before==after,
                'changedPreferenceKeys':changed,'personalBrowserTouched':False,'cleanNativeShutdownChecked':True}
        print(json.dumps(report),flush=True)
        if before!=after:
            raise RuntimeError('Disposable native window geometry changed the normal app preferences')
        return report
    finally:
        # Older candidates reproduce this bug. Restore only this Development
        # domain after it is stopped; do not touch the personal app's domain.
        require_stopped(app)
        if before!=domain(app.bundle):
            if before is None:
                subprocess.run(['defaults','delete',app.bundle],check=True,capture_output=True)
            else:
                with TemporaryDirectory(prefix='taiga-appkit-defaults-restore-') as temporary:
                    path=Path(temporary)/'original.plist';path.write_bytes(plistlib.dumps(before));path.chmod(0o600)
                    subprocess.run(['defaults','import',app.bundle,str(path)],check=True,capture_output=True)
            if before!=domain(app.bundle):raise RuntimeError('Could not restore the Development preferences')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app',type=Path)
    args=parser.parse_args()
    exercise(args.app)
