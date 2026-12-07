"""Check background tab controls and passive page probes in signed TAIGA."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread

from check_media_playback import wait_until
from check_video_frames import Fixture
from check_webrtc import native_command


def read_page(command, tab, expression):
    result = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate',
                             'params': {'expression': expression, 'returnByValue': True}})
    assert 'exceptionDetails' not in result, result
    return result['result'].get('value')


def was_activated(command, tab):
    return read_page(command, tab, 'navigator.userActivation.hasBeenActive')


def check(command, base, case):
    first = command('open', {'url': base + '/empty'})['id']
    assert any(row['id'] == first and row['active'] for row in command('tabs', {}))
    args = {'url': base + ('/empty' if case == 'memory' else '/cross')}
    if case == 'open':
        args['background'] = True
    second = command('open', args)['id']
    try:
        if case == 'open':
            assert any(row['id'] == first and row['active'] for row in command('tabs', {})), \
                'Background open replaced the active tab'
        else:
            assert command('activate', {'tab': first})['id'] == first
        wait_until(lambda: read_page(command, second, 'document.title === "TAIGA video frame fixture"'))
        assert was_activated(command, second) is False
        if case == 'memory':
            # Keep the page alive after the activity probe so the result can be read.
            assert read_page(command, second, 'document.body.append(document.createElement("video")); true')
            trimmed = command('memory', {'operation': 'trim', 'tab': second})
            assert trimmed['results'] == [{'id': second, 'action': 'protected'}]
            assert was_activated(command, second) is False, 'Memory inspection granted user activation'
            return
        result = wait_until(lambda: command('video_translation', {'tab': second, 'operation': 'status'}),
                            lambda value: value['phase'] == 'ready')
        assert result['phase'] == 'ready'
        assert was_activated(command, second) is False, 'Reading video status granted user activation'
        if case == 'open':
            assert command('evaluate', {'tab': second, 'expression': 'navigator.userActivation.hasBeenActive'})
        assert any(row['id'] == first and row['active'] for row in command('tabs', {})), \
            'Reading video translation status replaced the active tab'
        if case == 'status':
            def lifecycle(state):
                command('cdp', {'tab': second, 'method': 'Page.setWebLifecycleState',
                                'params': {'state': state}})
            lifecycle('frozen')
            try:
                try:
                    command('video_translation', {'tab': second, 'operation': 'status'})
                except RuntimeError as error:
                    assert 'Вкладка спит' in str(error)
                else:
                    raise AssertionError('Status accepted a frozen tab')
                rows = command('tabs', {})
                assert any(row['id'] == first and row['active'] for row in rows)
                assert any(row['id'] == second and row['frozen'] for row in rows)
            finally:
                lifecycle('active')
            result = command('video_translation', {'tab': second, 'operation': 'translate'})
            assert result['phase'] == 'translated' and result['liveVoice'] is True
            assert any(row['id'] == second and row['active'] for row in command('tabs', {}))
    finally:
        command('close', {'tab': second})
        command('close', {'tab': first})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--case', choices=('open', 'status', 'memory'))
    args = parser.parse_args()
    cases = (args.case,) if args.case else ('open', 'status', 'memory')
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        server.actions = []
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_command(args.app) as command:
                for case in cases:
                    check(command, f'http://127.0.0.1:{server.server_port}', case)
                print(json.dumps({'build': int(command('status', {})['build']), 'passed': cases}))
        finally:
            server.shutdown()


if __name__ == '__main__':
    main()
