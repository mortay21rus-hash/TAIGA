"""Check real foreground activation; never inspect page text or personal records.

--control performs only window/status operations in an explicitly bound running
app. --app creates and removes an isolated Development profile and owned page.
"""
import argparse
import json
from pathlib import Path
import time

from check_webrtc import native_test_profile, wait_for
from taiga_mcp import LocalControl
from taiga_update import write_json
from update_platform import inspect_app, executable_owners


def focused_family(geometry):
    windows = {w['number']: w for w in geometry['nativeWindows']}
    key = next((w for w in windows.values() if w['key']), None)
    visited = set()
    while key and key['number'] not in visited:
        visited.add(key['number'])
        if key['main']:
            return key['visible'] and not geometry['miniaturized']
        key = windows.get(key['parent'])
    return False


def check(command, proof, require_inactive):
    original = command('status', {})
    before = command('geometry', {'diagnostics': True})
    proof.update(build=original['build'], beforeActive=before['appActive'],
                 beforeMinimized=before['miniaturized'])
    if require_inactive:
        assert not before['appActive'], 'The requested background-app prerequisite is not present'
    if not before['appActive']:
        command('window', {'diagnostics': True})
        time.sleep(.2)
        assert not command('geometry', {})['appActive'], 'A geometry-only request activated the app'
        proof['geometryReadDoesNotActivate'] = True
    command('window', {'focus': True})
    deadline = time.monotonic() + 4
    while True:
        state = command('geometry', {'diagnostics': True})
        if state['appActive'] and focused_family(state):
            break
        if time.monotonic() >= deadline:
            proof.update(afterActive=state['appActive'], focusedBrowserFamily=focused_family(state),
                         visiblePageSurfaces=len(state['surfaces']))
            raise AssertionError('MCP focus did not activate the real browser window')
        time.sleep(.1)
    after = command('status', {})
    for key in ['profile', 'build', 'tabs', 'private', 'privateContext']:
        assert after[key] == original[key], 'Activation changed the browser state: ' + key
    proof.update(afterActive=True, focusedBrowserFamily=True, nativeStatePreserved=True,
                 pageTextRead=False, personalRecordsRead=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument('--app', type=Path)
    target.add_argument('--control', type=Path)
    parser.add_argument('--required-bundle', choices=['app.taiga.browser', 'app.taiga.browser.agent'])
    parser.add_argument('--running-app', type=Path, help='exact running bundle for a PID-preservation check')
    parser.add_argument('--require-inactive', action='store_true')
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    proof = {'complete': False}
    try:
        if args.app:
            with native_test_profile(args.app, foreground=False) as (command, _):
                app = inspect_app(args.app)
                pids = set(executable_owners(app))
                assert len(pids) == 1
                page = command('open', {'url': 'data:text/html,<html lang="ru"><title>TAIGA owned activation</title><input>'})['id']
                wait_for(lambda: command('evaluate', {'tab': page, 'expression':
                                                     'document.title==="TAIGA owned activation"'}))
                check(command, proof, args.require_inactive)
                assert set(executable_owners(app)) == pids, 'Activation launched another native instance'
                proof['sameNativeProcess'] = True
            proof['ownedProfileRemoved'] = True
        else:
            if not args.required_bundle:
                parser.error('--control requires an exact --required-bundle')
            app = inspect_app(args.running_app) if args.running_app else None
            if app:
                assert app.bundle == args.required_bundle
                pids = set(executable_owners(app))
                assert len(pids) == 1
            check(LocalControl(args.control, required_bundle=args.required_bundle).command,
                  proof, args.require_inactive)
            if app:
                assert set(executable_owners(app)) == pids
                proof['sameNativeProcess'] = True
        proof['complete'] = True
    finally:
        write_json(args.report, proof)
        print(json.dumps(proof))
