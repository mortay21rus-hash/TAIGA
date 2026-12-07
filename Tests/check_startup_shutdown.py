"""Fresh personal startup/quit, including ordinary AppKit state and early reopen.

Uses a stopped signed Development app and one synthetic profile at a time.
Default-directory cases require that the Development folder does not exist and
create/remove only that new fixture. Live user profiles are never opened.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
from uuid import uuid4

from taiga_update import write_json
from update_platform import inspect_app, executable_owners, running_owner

CASES = ['ordinary', 'isolated', 'early-quit', 'reopen-during-quit',
         'normal-launch', 'default-development', 'default-reopen']


def scenario(app, case, result, *, external_launch=False):
    result['complete'] = False
    assert app.bundle == 'app.taiga.browser.dev' and not executable_owners(app)
    default = case in ['default-development', 'default-reopen']
    if default:
        profile = Path.home() / 'Library/Application Support/TAIGA Development'
        assert not profile.exists() and not profile.is_symlink(), 'An existing default profile must be preserved'
        profile.mkdir(mode=0o700)
    else:
        profile = Path(tempfile.mkdtemp(prefix='taiga-startup-check-')).resolve()
    suite = None
    launch = ['/usr/bin/open', '-g' if default or case == 'normal-launch' else '-gn']
    if not default:
        prefix = 'app.taiga.qa.' if case == 'isolated' else 'app.taiga.tests.'
        suite = prefix + 'startup.' + uuid4().hex
        launch += ['--env', 'TAIGA_DATA_DIR=' + str(profile), '--env', 'TAIGA_DEFAULTS_SUITE=' + suite]
    launch += ['-a', str(app.path)]
    owner = None
    result.update(build=app.build, ordinaryAppKit=case != 'isolated', complete=False)
    try:
        if external_launch:
            assert case == 'default-development'
            print('READY: fresh empty Development folder reserved; launch through CUA now', flush=True)
            input('Continue after the first native accessibility snapshot.\n')
        else:
            subprocess.run(launch, check=True)
        deadline = time.monotonic() + 25
        while owner is None:
            try:
                owner = running_owner(app, profile)
            except (OSError, RuntimeError):
                if time.monotonic() >= deadline:
                    raise RuntimeError('Owned startup did not expose its control endpoint')
                time.sleep(.1)
        command = owner.control.command
        result['initialProfile'] = command('status', {})['profile']
        assert result['initialProfile'] == 'personal'
        if case != 'early-quit':
            deadline = time.monotonic() + 25
            while True:
                extensions = command('extensions', {})
                if extensions['available'] and not extensions['loading']:
                    break
                if time.monotonic() >= deadline:
                    raise RuntimeError('Fresh startup extension bootstrap did not finish')
                time.sleep(.1)
            result['extensionCount'] = len(extensions['extensions'])
        geometry = command('geometry', {'diagnostics': True})
        result.update(nativeWindows=len(geometry['nativeWindows']),
                      visibleSurfaces=len(geometry['surfaces']),
                      modalWindowOpen=geometry['modalWindowOpen'])
        assert not geometry['modalWindowOpen'] and not geometry['modelSheetOpen']
        if case == 'default-reopen':
            subprocess.run(launch, check=True)
        command('quit', {})
        if case == 'reopen-during-quit' and executable_owners(app):
            # Reopen always carries the same owned data/suite if macOS races exit.
            subprocess.run([arg for arg in launch if arg != '-gn'][:1] +
                           ['-g'] + launch[2:], check=True)
        deadline = time.monotonic() + 15
        while executable_owners(app) and time.monotonic() < deadline:
            time.sleep(.1)
        result['normalExit'] = not executable_owners(app)
        if case == 'reopen-during-quit' and not result['normalExit']:
            owner = running_owner(app, profile)
            command = owner.control.command
            tab = command('open', {'url': 'data:text/html,<title>TAIGA healthy reopened owner</title>'})['id']
            deadline = time.monotonic() + 15
            while not command('evaluate', {'tab': tab, 'expression': 'document.title==="TAIGA healthy reopened owner"'}):
                if time.monotonic() >= deadline:
                    raise RuntimeError('Reopened owned process is not healthy')
                time.sleep(.1)
            result['reopenRecoveredHealthyOwner'] = True
            command('quit', {})
            deadline = time.monotonic() + 15
            while executable_owners(app) and time.monotonic() < deadline:
                time.sleep(.1)
            result['normalExit'] = not executable_owners(app)
        if not result['normalExit']:
            state = command('status', {})
            result['stillResponding'] = True
            result['remainingTabs'] = state['tabs']
            try:
                command('open', {'url': 'data:text/html,<title>TAIGA owned shutdown probe</title>'})
                result['transitionBlocksOpen'] = False
            except RuntimeError as error:
                result['transitionBlocksOpen'] = 'перехода' in str(error)
            raise RuntimeError('Fresh personal browser did not finish normal quit')
        result['complete'] = True
    finally:
        # A failed scenario contains only our empty/new-tab fixture. Preserve
        # unknown owners; terminate only the exact tracked Development process.
        if owner and executable_owners(app).get(owner.pid) == owner.stamp:
            os.kill(owner.pid, signal.SIGTERM)
            deadline = time.monotonic() + 5
            while executable_owners(app) and time.monotonic() < deadline:
                time.sleep(.1)
            if executable_owners(app).get(owner.pid) == owner.stamp:
                os.kill(owner.pid, signal.SIGKILL)
            result['ownedFailedProcessStopped'] = True
        deadline = time.monotonic() + 25
        while executable_owners(app) and time.monotonic() < deadline:
            time.sleep(.1)
        if executable_owners(app):
            result['protectedProfileRetained'] = str(profile)
            raise RuntimeError('Development still has an owner; test profile retained')
        while True:
            probe = subprocess.run(['/usr/sbin/lsof', '-nP', '-F', 'p', '+D', str(profile)],
                                   capture_output=True, text=True)
            if probe.returncode == 1 and not probe.stdout.strip() and not probe.stderr.strip():
                break
            if time.monotonic() >= deadline:
                result['protectedProfileRetained'] = str(profile)
                raise RuntimeError('Owned profile is still open; retained')
            time.sleep(.1)
        shutil.rmtree(profile)
        if suite:
            subprocess.run(['defaults', 'delete', suite], capture_output=True)
        result['ownedProfileRemoved'] = True


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--case', choices=CASES)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--external-launch', action='store_true', help='reserve a fresh default Development folder for CUA startup')
    args = parser.parse_args()
    if args.external_launch and args.case != 'default-development':
        parser.error('--external-launch requires --case default-development')
    app = inspect_app(args.app)
    proof = {'complete': False, 'cases': {}}
    try:
        for name in [args.case] if args.case else CASES:
            result = proof['cases'][name] = {}
            try:
                scenario(app, name, result, external_launch=args.external_launch)
            except Exception as error:
                result['error'] = str(error)
            print(json.dumps({name: result}), flush=True)
            if executable_owners(app):
                break
        proof['complete'] = all(r['complete'] for r in proof['cases'].values())
    finally:
        write_json(args.report, proof)
    raise SystemExit(0 if proof['complete'] else 1)
