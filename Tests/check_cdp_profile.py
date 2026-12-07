"""Exercise context-sensitive CDP commands in a signed Development app with disposable profiles."""
import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

from check_webrtc import Handler, native_command, wait_for


PERMISSION_QUERY = "navigator.permissions.query({name:'geolocation'}).then(status => status.state)"


def extension_cookie_scope(command, source_tab, origin, package):
    (package / 'manifest.json').write_text(json.dumps({
        'manifest_version': 3, 'name': 'TAIGA Debugger Fixture', 'version': '1.0',
        'permissions': ['debugger', 'tabs'],
        'host_permissions': ['http://127.0.0.1/*', 'https://127.0.0.1/*'],
    }))
    (package / 'fixture.html').write_text('<!doctype html><title>Debugger fixture extension</title>')
    extension = command('cdp', {'tab': source_tab, 'method': 'Extensions.loadUnpacked',
                               'params': {'path': str(package)}})['id']
    tab = command('open', {'url': f'chrome-extension://{extension}/fixture.html'})['id']
    try:
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression':
            'document.title === "Debugger fixture extension"'}))
        expression = """
            (async () => {
                const tabs = await chrome.tabs.query({});
                const matches = tabs.filter(tab => tab.url === ADDRESS);
                if (matches.length !== 1) throw Error('Missing isolated fixture tab');
                const target = {tabId: matches[0].id};
                await chrome.debugger.attach(target, '1.3');
                try {
                    const data = await chrome.debugger.sendCommand(target, 'Storage.getCookies');
                    return data.cookies.map(cookie => cookie.name)
                        .filter(name => name.startsWith('taiga_fixture_')).sort();
                } finally {
                    await chrome.debugger.detach(target);
                }
            })()
        """.replace('ADDRESS', json.dumps(origin + '/'))
        response = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
            'expression': expression, 'awaitPromise': True, 'returnByValue': True}})
        assert 'exceptionDetails' not in response, 'The fixture extension debugger command failed'
        return response['result'].get('value')
    finally:
        command('close', {'tab': tab})
        wait_for(lambda: all(row['id'] != tab for row in command('tabs', {})))


def exercise(command, origin, package):
    report = {'build': command('status', {})['build'], 'checks': {}}
    checks = report['checks']

    def cdp(tab, method, **params):
        return command('cdp', {'tab': tab, 'method': method, 'params': params})

    def evaluate(tab, expression):
        return cdp(tab, 'Runtime.evaluate', expression=expression, awaitPromise=True,
                   returnByValue=True)['result'].get('value')

    def open_fixture():
        tab = command('open', {'url': origin + '/'})['id']
        wait_for(lambda: evaluate(tab, 'location.origin') == origin)
        return tab

    def switch(profile):
        command('profile', {'profile': profile})
        wait_for(lambda: command('status', {})['profile'] == profile
                 and command('extensions', {})['available'])

    def context(tab):
        return cdp(tab, 'Target.getTargetInfo')['targetInfo']['browserContextId']

    def rejected(tab, method, message, **params):
        try:
            cdp(tab, method, **params)
        except RuntimeError as error:
            return message in str(error)
        return False

    def storage_names(tab, **params):
        return {item['name'] for item in cdp(tab, 'Storage.getCookies', **params)['cookies']
                if item['name'].startswith('taiga_fixture_')}

    def add_cookie(tab, name):
        return evaluate(tab, f"document.cookie='{name}=fixture; Path=/'; document.cookie.includes('{name}=')")

    agent_cookie = 'taiga_fixture_agent'
    personal_cookie = 'taiga_fixture_personal'
    added_cookie = 'taiga_fixture_added'
    foreign_message = 'Browser context does not belong to this target'
    permission = {'permission': {'name': 'geolocation'}, 'setting': 'denied', 'origin': origin}
    try:
        switch('personal')
        personal = open_fixture()
        assert add_cookie(personal, personal_cookie) and evaluate(personal, PERMISSION_QUERY) == 'prompt'
        personal_context = context(personal)
        switch('agent')
        agent = open_fixture()
        assert add_cookie(agent, agent_cookie)
        agent_context = context(agent)
        explicit = {'browserContextId': agent_context}
        foreign = {'browserContextId': personal_context}
        assert agent_context != personal_context
        assert evaluate(agent, PERMISSION_QUERY) == 'prompt'

        checks['browser_version_available'] = bool(cdp(agent, 'Browser.getVersion').get('product'))
        checks['process_info_available'] = bool(cdp(agent, 'SystemInfo.getProcessInfo').get('processInfo'))
        checks['implicit_storage_uses_agent'] = storage_names(agent) == {agent_cookie}
        checks['explicit_storage_uses_agent'] = storage_names(agent, **explicit) == {agent_cookie}
        checks['extension_debugger_uses_agent'] = extension_cookie_scope(command, agent, origin, package) == [agent_cookie]
        checks['foreign_storage_read_rejected'] = rejected(
            agent, 'Storage.getCookies', foreign_message, **foreign)
        added = [{'url': origin + '/', 'name': added_cookie, 'value': 'fixture'}]
        checks['foreign_storage_write_rejected'] = rejected(
            agent, 'Storage.setCookies', foreign_message, cookies=added, **foreign)
        checks['foreign_storage_clear_rejected'] = rejected(
            agent, 'Storage.clearCookies', foreign_message, **foreign)
        cdp(agent, 'Storage.setCookies', cookies=added, **explicit)
        checks['storage_write_visible_to_agent'] = evaluate(agent, f"document.cookie.includes('{added_cookie}=')")
        cdp(agent, 'Storage.clearCookies')
        checks['implicit_storage_clear_uses_agent'] = (
            evaluate(agent, f"!document.cookie.includes('{agent_cookie}=') && !document.cookie.includes('{added_cookie}=')")
            and not storage_names(agent))

        checks['foreign_permission_rejected'] = rejected(
            agent, 'Browser.setPermission', foreign_message, **foreign, **permission)
        cdp(agent, 'Browser.setPermission', **explicit, **permission)
        checks['explicit_permission_uses_agent'] = evaluate(agent, PERMISSION_QUERY) == 'denied'
        cdp(agent, 'Browser.resetPermissions')
        checks['implicit_permission_reset_uses_agent'] = evaluate(agent, PERMISSION_QUERY) == 'prompt'
        cdp(agent, 'Browser.grantPermissions', permissions=['geolocation'], origin=origin, **explicit)
        checks['explicit_grant_uses_agent'] = evaluate(agent, PERMISSION_QUERY) == 'granted'
        cdp(agent, 'Browser.setPermission', **permission)
        checks['implicit_permission_uses_agent'] = evaluate(agent, PERMISSION_QUERY) == 'denied'
        peer = open_fixture()
        assert evaluate(peer, PERMISSION_QUERY) == 'denied'
        command('close', {'tab': agent})
        wait_for(lambda: all(row['id'] != agent for row in command('tabs', {})))
        checks['permission_override_removed_when_owner_closes'] = (
            evaluate(peer, PERMISSION_QUERY) == 'prompt')

        checks['foreign_download_setting_rejected'] = rejected(
            peer, 'Browser.setDownloadBehavior', foreign_message, behavior='deny', **foreign)
        cdp(peer, 'Browser.setDownloadBehavior', behavior='deny', **explicit)
        cdp(peer, 'Browser.setDownloadBehavior', behavior='default')
        checks['download_cancel_rejects_foreign_context'] = rejected(
            peer, 'Browser.cancelDownload', foreign_message, guid='owned-fixture', **foreign)
        checks['download_cancel_reaches_agent_context'] = rejected(
            peer, 'Browser.cancelDownload', 'No download item found', guid='owned-fixture', **explicit)

        switch('personal')
        wait_for(lambda: evaluate(personal, 'location.origin') == origin)
        checks['personal_cookie_unchanged'] = storage_names(personal) == {personal_cookie}
        checks['personal_permission_unchanged'] = evaluate(personal, PERMISSION_QUERY) == 'prompt'
    finally:
        print(json.dumps(report, indent=2), flush=True)
    assert all(checks.values()), checks


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-cdp-fixture-') as package, \
            ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with native_command(args.app) as command:
                exercise(command, f'http://127.0.0.1:{server.server_port}', Path(package))
        finally:
            server.shutdown()
            thread.join()


if __name__ == '__main__':
    main()
