"""Verify native assistant selection, both panel positions and profile persistence."""

import argparse
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread

from check_panel_layout import Fixture
from check_translation_switch import until
from check_webrtc import native_test_profile


PRESETS = {
    'chatgpt': ('ChatGPT', 'https://chatgpt.com/?temporary-chat=true'),
    'assistant:alice': ('Alice', 'https://alice.yandex.ru/'),
    'assistant:gigachat': ('GigaChat', 'https://giga.chat/'),
    'assistant:grok': ('Grok', 'https://grok.com/'),
    'assistant:claude': ('Claude', 'https://claude.ai/'),
    'assistant:qwen': ('Qwen', 'https://chat.qwen.ai/'),
    'assistant:kimi': ('Kimi', 'https://www.kimi.com/'),
}


def verify_icons(app):
    sources = Path(__file__).resolve().parents[1] / 'Resources/MiniApps'
    assets = app / 'Contents/Resources/MiniApps'
    hashes = set()
    for brand, _ in PRESETS.values():
        path = assets / (brand + '.png')
        data = path.read_bytes()
        assert data == (sources / path.name).read_bytes() and data.startswith(b'\x89PNG\r\n\x1a\n')
        hashes.add(sha256(data).hexdigest())
    assert len(hashes) == len(PRESETS), 'Two assistants share an icon'


def check(command, restart, origin):
    def mini(**args):
        return command('miniapps', args)

    def selected():
        return mini()['assistant']

    initial = mini()
    normal_tabs = command('tabs', {})
    assert selected()['id'] == 'chatgpt' and not selected()['live']
    assert {row['id']: row['url'] for row in initial['assistantPresets']} == {
        key: value[1] for key, value in PRESETS.items()}
    for key in PRESETS:
        state = mini(operation='settings', assistantID=key)['assistant']
        assert state['id'] == key and not state['live'] and not state['open']
    custom = mini(operation='add_assistant', title='Локальный чат', url=origin + '/chat')['assistant']
    assert custom['url'] == origin + '/chat' and not custom['live']
    assert mini()['apps'][-1]['id'] == custom['id']
    command('window', {'focus': True})
    tab = mini(operation='open_assistant', side='left')['assistant']['tab']

    def run(expression):
        return command('evaluate', {'tab':tab, 'expression':expression})

    until(lambda: run('Boolean(window.layoutStamp)'), 'Custom assistant did not load')
    stamp = run('layoutStamp')

    def position():
        # AppKit may still have the main window occluded when Chromium finishes
        # loading the child. Bring the owned window forward before measuring.
        command('window', {'focus': True})
        until(lambda: len(command('geometry', {})['surfaces']) == 1, 'Assistant surface did not become visible', timeout=8)
        geometry = command('geometry', {})
        assert len(geometry['surfaces']) == 1, geometry['surfaces']
        surface = geometry['surfaces'][0]
        assert surface['width'] >= 320
        return surface['x'] - geometry['window']['x']

    left = position()
    assert left < 75 and selected()['inMiniApp']
    assert mini(operation='open_assistant', side='right')['assistant']['tab'] == tab
    assert position() > left + 150 and not selected()['inMiniApp'] and run('layoutStamp') == stamp
    mini(operation='settings', showRail=False)
    assert position() > 150 and selected()['open'], 'Hiding the rail hid the right-side assistant'
    mini(operation='settings', showRail=True)
    assert run('location.href') == origin + '/chat' and run('layoutStamp') == stamp
    mini(operation='settings', assistantID='assistant:alice')
    assert not selected()['live'] and run('layoutStamp') == stamp, 'Selecting an assistant replaced a live document'
    mini(operation='settings', assistantID=custom['id'])
    assert selected()['tab'] == tab and selected()['open']
    mini(operation='hide', id=custom['id'])
    assert not selected()['open'] and selected()['live']
    assert command('tabs', {}) == normal_tabs
    restart()
    assert selected()['id'] == custom['id'] and not selected()['live'], 'Choice did not survive a cold restart lazily'
    command('profile', {'profile':'work'})
    until(lambda: command('status', {})['profile'] == 'work' and command('extensions', {})['available'], 'Work profile did not start')
    assert selected()['id'] == 'chatgpt', 'Personal assistant choice leaked into the Work profile'
    command('profile', {'profile':'agent'})
    until(lambda: command('status', {})['profile'] == 'agent' and command('extensions', {})['available'], 'Agent profile did not return')
    assert selected()['id'] == custom['id']
    mini(operation='remove', id=custom['id'])
    assert selected()['id'] == 'chatgpt'
    return {'build': command('status', {})['build'], 'distinctBundledIcons': len(PRESETS),
            'distinctPanelPositions': True, 'sameDocumentKept': True, 'ordinaryTabsUnchanged': True,
            'rightPanelWorksWithoutRail': True, 'profileIsolation': True, 'persistedAcrossRestart': True,
            'removedCustomFallsBackToChatGPT': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    verify_icons(args.app)
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_test_profile(args.app, foreground=True) as (command, restart):
                result = check(command, restart, f'http://127.0.0.1:{server.server_port}')
        finally:
            server.shutdown()
    result['cleanNativeExit'] = True
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))
