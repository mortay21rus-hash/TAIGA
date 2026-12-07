"""Exact ordinary/private foreground targets; disposable synthetic pages only."""
import argparse
from contextlib import contextmanager, nullcontext
import json
import os
from pathlib import Path
import subprocess
import sys

from check_webrtc import native_test_profile, wait_for
from check_window_activation import focused_family
from taiga_update import write_json
from update_platform import executable_owners, inspect_app

PAGE = 'data:text/html,<html lang="ru"><title>TAIGA owned private focus</title><textarea id="draft">owned-unsent-draft</textarea>'


@contextmanager
def mcp_control(profile, proof):
    assert profile.name.startswith('taiga-webrtc-check-')
    script = Path(__file__).resolve().parents[1] / 'Scripts/taiga_mcp.py'
    environment = {**os.environ, 'TAIGA_CONTROL_FILE': str(profile / 'control.json')}
    with subprocess.Popen([sys.executable, str(script)], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env=environment, text=True) as server:
        sequence = 0

        def rpc(method, params):
            nonlocal sequence
            sequence += 1
            server.stdin.write(json.dumps({'jsonrpc': '2.0', 'id': sequence,
                                          'method': method, 'params': params}) + '\n')
            server.stdin.flush()
            response = server.stdout.readline()
            if not response:
                raise RuntimeError('Owned MCP stdio server closed its output')
            response = json.loads(response)
            assert response['id'] == sequence and 'error' not in response
            return response['result']

        def command(action, params):
            name = 'taiga_window' if action == 'geometry' else 'taiga_' + action
            response = rpc('tools/call', {'name': name, 'arguments': params})
            text = response['content'][0]['text']
            if response.get('isError'):
                raise RuntimeError(text)
            return json.loads(text)

        try:
            rpc('initialize', {'protocolVersion': '2025-03-26', 'capabilities': {},
                               'clientInfo': {'name': 'TAIGA owned acceptance', 'version': '1'}})
            catalog = rpc('tools/list', {})['tools']
            assert {'taiga_private_windows', 'taiga_text_edit'} <= {t['name'] for t in catalog}
            proof.update(freshStdioMCP=True, advertisedToolCount=len(catalog))
            yield command
        finally:
            server.stdin.close()
            server.wait(timeout=5)


def check(c, app, proof, activate=None):
    children = []
    targets = [('ordinary', c, False)]
    try:
        c('open', {'url': PAGE})
        for index in range(2):
            child = c('private_windows', {'operation': 'open'})
            children.append(child)

            def command(action, params, identifier=child['id']):
                return c('private_windows', {'operation': 'command', 'id': identifier,
                                             'command': {'action': action, **params}})

            command('open', {'url': PAGE})
            targets.append(('private-' + str(index + 1), command, True))
        pids = set(executable_owners(app))
        child_pids = {child['pid'] for child in children}
        ordinary, = pids - child_pids
        assert len(pids) == 3 and child_pids <= pids
        target_pids = [ordinary, *[child['pid'] for child in children]]
        helper = app.path / 'Contents/Helpers/TAIGA Activation'
        if helper.exists():
            for arguments in [[], ['--pid', str(ordinary)]]:
                rejected = subprocess.run([str(helper), *arguments], capture_output=True)
                assert rejected.returncode == 64, 'Activation helper accepted an unrelated parent/target argument'
            proof['helperRejectsUnrelatedParentAndTargetArguments'] = True
        statuses = []
        for _, command, private in targets:
            wait_for(lambda: command('evaluate', {'expression':
                     'document.title==="TAIGA owned private focus" && !!document.querySelector("#draft")'}))
            status = command('status', {})
            assert status['private'] is private and status['privateContext'] is private
            statuses.append(status)
        proof['build'] = statuses[0]['build']
        proof['sameBundleNativeProcesses'] = len(pids)
        proof['transitions'] = []
        for index in [0, 1, 2, 0, 2, 1, 0]:
            name, command, _ = targets[index]
            before = command('geometry', {'diagnostics': True})
            step = {'target': name, 'beforeActive': before['appActive']}
            proof['transitions'].append(step)
            if activate:
                activate(target_pids[index])
            try:
                command('window', {'focus': True})
            except RuntimeError as error:
                step['error'] = str(error)
                raise
            after = wait_for(lambda: (lambda g: g if g['appActive'] and focused_family(g) else None)(
                command('geometry', {'diagnostics': True})))
            step.update(afterActive=after['appActive'], focusedBrowserFamily=True)
            for other, (_, other_command, _) in enumerate(targets):
                assert other_command('geometry', {})['appActive'] is (other == index)
                current = other_command('status', {})
                for key in ['build', 'profile', 'tabs', 'private', 'privateContext']:
                    assert current[key] == statuses[other][key]
                assert other_command('evaluate', {'expression': 'draft.value==="owned-unsent-draft"'})
            assert set(executable_owners(app)) == pids
        proof.update(exactTargets=True, sameNativeProcesses=True, syntheticDraftsPreserved=True,
                     privateContextsPreserved=True, noApplicationCopies=True)
    finally:
        for child in reversed(children):
            c('private_windows', {'operation': 'close', 'id': child['id']})
            wait_for(lambda: not Path(child['directory']).exists())
        proof['ownedPrivateRootsRemoved'] = True


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--mcp', action='store_true', help='use a fresh real MCP stdio adapter')
    args = parser.parse_args()
    proof = {'complete': False}
    try:
        app = inspect_app(args.app)
        profiles = []
        with native_test_profile(args.app, foreground=False, prepare_profile=profiles.append) as (command, _):
            with mcp_control(profiles[0], proof) if args.mcp else nullcontext(command) as control:
                check(control, app, proof)
        proof.update(complete=True, ownedProfileRemoved=True)
    finally:
        write_json(args.report, proof)
        print(json.dumps(proof))
