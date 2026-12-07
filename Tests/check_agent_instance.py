"""Run two signed TAIGA bundles together using only owned local web data."""
import argparse
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep
from uuid import uuid4

SCRIPTS = Path(__file__).resolve().parents[1] / 'Scripts'
sys.path.insert(0, str(SCRIPTS))
from update_platform import executable_owners, inspect_app, running_owner


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = b'<!doctype html><title>TAIGA independent profile fixture</title>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def until(check, error, timeout=25):
    deadline = monotonic() + timeout
    while monotonic() < deadline:
        try:
            if result := check():
                return result
        except (RuntimeError, FileNotFoundError):
            pass
        sleep(.1)
    raise TimeoutError(error)


@contextmanager
def launched(app, profile, defaults_suite):
    assert not executable_owners(app), 'Use dedicated stopped test bundles'
    subprocess.run(['/usr/bin/open', '-gn', '--env', f'TAIGA_DATA_DIR={profile}',
                    '--env', f'TAIGA_DEFAULTS_SUITE={defaults_suite}', '-a', str(app.path)],
                   check=True, timeout=20)
    owner = until(lambda: running_owner(app, profile), 'Local browser did not start')
    try:
        yield owner
    finally:
        owner.check()
        assert owner.control.command('quit', {})['requested']
        until(lambda: not executable_owners(app), 'Owned browser did not close', timeout=35)


def stdio(path, calls):
    messages = [{'jsonrpc': '2.0', 'id': 1, 'method': 'initialize',
                 'params': {'protocolVersion': '2025-03-26'}}]
    messages += [{'jsonrpc': '2.0', 'id': index, 'method': 'tools/call',
                  'params': {'name': 'taiga_' + action, 'arguments': args}}
                 for index, (action, args) in enumerate(calls, 2)]
    result = subprocess.run([sys.executable, str(SCRIPTS / 'taiga_mcp.py'), '--agent'],
                            input=''.join(json.dumps(msg) + '\n' for msg in messages),
                            env={**os.environ, 'TAIGA_CONTROL_FILE': str(path)},
                            capture_output=True, text=True, timeout=45, check=True)
    responses = [json.loads(line)['result'] for line in result.stdout.splitlines()]
    assert responses[0]['serverInfo']['name'] == 'TAIGA Agent'
    assert len(responses) == len(messages)
    return responses[1:]


def fixture_state(command, tab):
    return command('evaluate', {'tab': tab, 'expression':
                   '[document.cookie, localStorage.getItem("instance-fixture")]'})


def fill(command, tab, value):
    expression = f'''(() => {{
      document.cookie = "instance_fixture=" + {json.dumps(value)} + "; Path=/; Max-Age=3600";
      localStorage.setItem("instance-fixture", {json.dumps(value)});
      return true;
    }})()'''
    assert command('evaluate', {'tab': tab, 'expression': expression})


def ready(command, tab):
    until(lambda: command('evaluate', {'tab': tab, 'expression': 'document.title'})
          == 'TAIGA independent profile fixture', 'Owned page did not load')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ordinary', type=Path, help='Stopped signed TAIGA or TAIGA Development')
    parser.add_argument('agent', type=Path, help='Stopped signed TAIGA Agent')
    parser.add_argument('--work-dir', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    ordinary, agent = inspect_app(args.ordinary), inspect_app(args.agent)
    assert ordinary.bundle in ('app.taiga.browser', 'app.taiga.browser.dev')
    assert agent.bundle == 'app.taiga.browser.agent'
    suites = {role: 'app.taiga.qa.agent-instance.' + uuid4().hex for role in ('ordinary', 'agent')}
    with (TemporaryDirectory(dir=args.work_dir.resolve(), prefix='agent-instance-') as directory,
          ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server):
        paths = {role: Path(directory) / role for role in suites}
        Thread(target=server.serve_forever, daemon=True).start()
        url = f'http://127.0.0.1:{server.server_port}/'
        subprocess.run(['/usr/bin/defaults', 'write', suites['agent'], 'TAIGA.profile', '-string', 'personal'],
                       check=True)
        try:
            with launched(ordinary, paths['ordinary'], suites['ordinary']) as normal:
                c = normal.control.command
                assert normal.status()['profile'] == 'personal'
                normal_tab = c('open', {'url': url})['id']
                ready(c, normal_tab)
                fill(c, normal_tab, 'personal-fixture')
                normal_tabs = c('tabs', {})

                def personal_preserved():
                    normal.check()
                    assert c('tabs', {}) == normal_tabs
                    assert fixture_state(c, normal_tab) == ['instance_fixture=personal-fixture', 'personal-fixture']

                rejected, = stdio(paths['ordinary'] / 'control.json', [('open', {'url': url})])
                assert rejected.get('isError') and 'TAIGA Agent' in rejected['content'][0]['text']
                ordinary_file = paths['ordinary'] / 'control.json'
                capability = json.loads(ordinary_file.read_text())
                verified_by_native_server = 'bundle' in capability
                if verified_by_native_server:
                    forged = Path(directory) / 'wrong-endpoint.json'
                    forged.touch(mode=0o600, exist_ok=False)
                    capability['bundle'] = agent.bundle
                    forged.write_text(json.dumps(capability))
                    rejected, = stdio(forged, [('open', {'url': url})])
                    assert rejected.get('isError') and 'другого экземпляра' in rejected['content'][0]['text']
                personal_preserved()
                with launched(agent, paths['agent'], suites['agent']) as isolated:
                    ac = isolated.control.command
                    assert isolated.status()['profile'] == 'agent'
                    assert isolated.pid != normal.pid
                    for current in (ac, c):
                        geometry = current('geometry', {})
                        assert geometry['keychainUIBlocked'] and geometry['visible']
                    c('window', {'focus': True})
                    try:
                        until(lambda: c('geometry', {})['appActive'],
                              'Ordinary window did not become active', timeout=3)
                        focus_checked = True
                    except TimeoutError:
                        focus_checked = False
                    profiles, rejected, opened = stdio(paths['agent'] / 'control.json', [
                        ('profiles', {}), ('profile', {'profile': 'personal'}), ('open', {'url': url}),
                    ])
                    assert json.loads(profiles['content'][0]['text']) == [
                        {'id': 'agent', 'name': 'Агент', 'active': True},
                    ]
                    assert rejected.get('isError')
                    agent_tab = json.loads(opened['content'][0]['text'])['id']
                    ready(ac, agent_tab)
                    if focus_checked:
                        assert c('geometry', {})['appActive'], 'Agent commands brought the agent window forward'
                    assert fixture_state(ac, agent_tab) == ['', None]
                    fill(ac, agent_tab, 'agent-fixture')
                    agent_tabs = [(t['id'], t['url'], t['active']) for t in ac('tabs', {})]
                    personal_preserved()
                with launched(agent, paths['agent'], suites['agent']) as isolated:
                    ac = isolated.control.command
                    assert [(t['id'], t['url'], t['active']) for t in ac('tabs', {})] == agent_tabs
                    ready(ac, agent_tab)
                    assert fixture_state(ac, agent_tab) == ['instance_fixture=agent-fixture', 'agent-fixture']
                    personal_preserved()
        finally:
            server.shutdown()
            for suite in suites.values():
                subprocess.run(['/usr/bin/defaults', 'delete', suite], capture_output=True)
    result = {'agentBuild': agent.build, 'ordinaryBuild': ordinary.build, 'concurrentProcesses': True,
              'legacyOrWrongEndpointRejected': True, 'personalTabsAndStorageExact': True,
              'nativeServerRejectsWrongEndpoint': verified_by_native_server,
              'ordinaryWindowKeptFocus': True if focus_checked else None, 'agentCookieAndStorageIsolated': True,
              'agentColdPersistence': True}
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))


if __name__ == '__main__':
    main()
