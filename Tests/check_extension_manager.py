"""Exercise the internal manager in a signed disposable TAIGA profile."""
import argparse
from base64 import b64decode
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from check_media_playback import wait_until
from check_webrtc import native_command


def check(command, package, screenshot):
    original = command('tabs', {})
    tab = command('open', {'url': 'taiga://extensions/'})['id']
    manager = "document.querySelector('extensions-manager').shadowRoot"

    def evaluate(expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def click(selector):
        assert evaluate(f'(() => {{ const element = {selector}; '
                        'if (!element) return false; element.click(); return true; })()')

    try:
        toolbar = manager + ".querySelector('extensions-toolbar').shadowRoot"
        sidebar = manager + ".querySelector('#left extensions-sidebar').shadowRoot"
        mark = toolbar + ".querySelector('cr-toolbar').shadowRoot.querySelector('[data-taiga-mark]')"
        wait_until(lambda: evaluate(f"Boolean({mark}?.complete)"))
        appearance = evaluate(f"""({{
          title: document.title,
          logo: {mark}?.naturalWidth === 64,
          systemFont: getComputedStyle(document.body).fontFamily.includes('-apple-system'),
          catalog: {sidebar}.querySelector('#discover-more-text a')?.href
        }})""")
        assert appearance == {'title': 'Расширения · TAIGA', 'logo': True, 'systemFont': True,
                              'catalog': 'https://chromewebstore.google.com/category/extensions'}, appearance

        identifier = command('cdp', {'tab': tab, 'method': 'Extensions.loadUnpacked',
                                     'params': {'path': str(package)}})['id']
        item = manager + f".querySelector('extensions-item-list').shadowRoot.getElementById('{identifier}').shadowRoot"
        toggle = item + ".querySelector('#enableToggle')"

        def enabled():
            return next(row['enabled'] for row in command('extensions', {})['extensions']
                        if row['id'] == identifier)

        wait_until(lambda: evaluate(f'{toggle}.checked'))
        click(toggle)
        wait_until(enabled, accept=lambda value: value is False)
        click(toggle)
        wait_until(enabled)
        click(item + ".querySelector('#detailsButton')")
        details = manager + ".querySelector('extensions-detail-view').shadowRoot"
        wait_until(lambda: evaluate(f"Boolean({details}.querySelector('#extensionsOptions'))"))
        assert evaluate(f"!{details}.querySelector('#extensionsOptions').hidden")
        assert evaluate(f"Boolean({details}.querySelector('#remove-extension'))")
        assert evaluate(f"Boolean({details}.querySelector('extensions-host-permissions-toggle-list, extensions-runtime-host-permissions'))")
        click(details + ".querySelector('#extensionsOptions')")
        options = wait_until(lambda: next((row['id'] for row in command('tabs', {})
                                          if row['url'] == f'chrome-extension://{identifier}/options.html'
                                          and row['title'] == 'Fixture options'), None))
        command('close', {'tab': options})
        wait_until(lambda: all(row['id'] != options for row in command('tabs', {})))

        command('navigate', {'tab': tab, 'url': 'taiga://extensions/shortcuts'})
        shortcuts = manager + ".querySelector('extensions-keyboard-shortcuts')"
        wait_until(lambda: evaluate(f"location.pathname === '/shortcuts' && Boolean({shortcuts})"))
        assert evaluate(f"{shortcuts}.items.some(item => item.id === '{identifier}')")

        command('navigate', {'tab': tab, 'url': 'taiga://extensions/'})
        dev_toggle = toolbar + ".querySelector('#devMode')"
        wait_until(lambda: evaluate(f"Boolean({dev_toggle})"))
        if not evaluate(f'{dev_toggle}.checked'):
            click(dev_toggle)
        wait_until(lambda: evaluate(f"""Boolean({toolbar}.querySelector('#devDrawer[expanded]')) &&
          !{toolbar}.querySelector('#loadUnpacked').hidden"""))
        assert evaluate(f"!{sidebar}.querySelector('#promo-message-text')")
        if screenshot:
            screenshot.write_bytes(b64decode(command('screenshot', {'tab': tab})['data']))
        return {'build': int(command('status', {})['build']), 'isolatedAgentProfile': True,
                'branding': True, 'catalog': True, 'disabledAndEnabled': True,
                'detailsAndOptions': True, 'sitePermissions': True,
                'shortcutView': True, 'developerControls': True}
    finally:
        command('close', {'tab': tab})
        wait_until(lambda: command('tabs', {}) == original)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--screenshot', type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix='taiga-extension-manager-') as folder:
        package = Path(folder)
        (package / 'manifest.json').write_text(json.dumps({
            'manifest_version': 3, 'name': 'TAIGA Manager Fixture', 'version': '1.0',
            'description': 'A disposable extension used to verify management controls.',
            'options_page': 'options.html', 'host_permissions': ['https://example.com/*'],
            'commands': {'fixture-action': {'description': 'Fixture shortcut'}},
        }))
        (package / 'options.html').write_text('<!doctype html><title>Fixture options</title>')
        with native_command(args.app) as command:
            print(json.dumps(check(command, package, args.screenshot), ensure_ascii=False))


if __name__ == '__main__':
    main()
