"""Observe CDP target creation in disposable Agent and Personal profiles."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import time
from threading import Thread

from check_extension_profile import Fixture
from check_webrtc import native_command, wait_for


def exercise(command, origin):
    report = {'build': command('status', {})['build'], 'cases': {}}

    def cdp(tab, method, **params):
        return command('cdp', {'tab': tab, 'method': method, 'params': params})

    def get_context(tab):
        return cdp(tab, 'Target.getTargetInfo')['targetInfo']['browserContextId']

    def switch(profile):
        command('profile', {'profile': profile})
        wait_for(lambda: command('status', {})['profile'] == profile
                 and command('extensions', {})['available'])

    def open_origin(profile):
        url = f'{origin}/?origin={profile}'
        tab = command('open', {'url': url})['id']
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression': 'location.href'}) == url)
        return tab

    def try_create(tab, case, expected_context, **params):
        url = f'{origin}/?created={case}'
        before = command('tabs', {})
        active = next(row['id'] for row in before if row['active'])
        try:
            target = cdp(tab, 'Target.createTarget', url=url, background=True, focus=False,
                         **params)['targetId']
        except RuntimeError as error:
            assert 'context' in str(error).lower(), 'Unexpected target creation error'
            report['cases'][case] = {'accepted': False,
                                     'profileMismatchRejected': 'Browser context does not belong' in str(error),
                                     'tabsUnchanged': command('tabs', {}) == before}
            return
        try:
            try:
                info = cdp(tab, 'Target.getTargetInfo', targetId=target)['targetInfo']
            except RuntimeError as error:
                if 'No target with given id found' not in str(error):
                    raise
                report['cases'][case] = {'accepted': True, 'targetDisappeared': True,
                                         'tabsUnchanged': command('tabs', {}) == before}
                return
            # Allow the native model to receive CEF's new background tab callback.
            time.sleep(.5)
            rows = command('tabs', {})
            report['cases'][case] = {'accepted': True,
                                     'profileMatch': info.get('browserContextId') == expected_context,
                                     'selectionUnchanged': next(row['id'] for row in rows if row['active']) == active,
                                     'addedNativeTab': sum(row['url'] == url for row in rows) == 1}
        finally:
            current = [row['id'] for row in command('tabs', {}) if row['url'] == url]
            if current:
                owned, = current
                command('close', {'tab': owned})
                wait_for(lambda: all(row['id'] != owned for row in command('tabs', {})))
            else:
                try:
                    cdp(tab, 'Target.closeTarget', targetId=target)
                except RuntimeError as error:
                    if 'No target with given id found' not in str(error):
                        raise

    switch('personal')
    personal = open_origin('personal')
    personal_context = get_context(personal)
    try_create(personal, 'personalImplicit', personal_context)
    switch('agent')
    agent = open_origin('agent')
    agent_context = get_context(agent)
    assert agent_context != personal_context
    try_create(agent, 'agentImplicit', agent_context)
    try_create(agent, 'agentExplicit', agent_context, browserContextId=agent_context)
    try_create(agent, 'agentTabTarget', agent_context, browserContextId=agent_context, forTab=True)
    try_create(agent, 'agentForeign', agent_context, browserContextId=personal_context)
    print(json.dumps(report, indent=2), flush=True)
    desired = {'accepted': True, 'profileMatch': True, 'selectionUnchanged': True, 'addedNativeTab': True}
    assert all(report['cases'][case] == desired
               for case in ('personalImplicit', 'agentImplicit', 'agentExplicit', 'agentTabTarget'))
    assert report['cases']['agentForeign'] == {
        'accepted': False, 'profileMismatchRejected': True, 'tabsUnchanged': True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with native_command(args.app) as command:
                exercise(command, f'http://127.0.0.1:{server.server_port}')
        finally:
            server.shutdown()
            thread.join()


if __name__ == '__main__':
    main()
