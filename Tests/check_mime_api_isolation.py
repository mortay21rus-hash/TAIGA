"""Keep public MIME extension functions working without exposing private APIs.

Runs two owned extensions with no host permissions in a disposable profile. No
private API is invoked and no user profile, account or remote host is accessed.
The accepted 156.0.8078.88 baseline is expected to fail the private API boundary;
the maintained candidate must pass before acceptance.
"""
import argparse
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from check_webrtc import native_test_profile, wait_for
from update_platform import inspect_app


def check(command, directory, cases):
    tabs = []
    try:
        driver = command('open', {'url': 'about:blank'})['id']
        tabs.append(driver)
        for declares_handler in (False, True):
            name = 'public-handler' if declares_handler else 'ordinary-extension'
            package = directory / name
            package.mkdir()
            manifest = {'manifest_version': 3, 'version': '1.0',
                        'name': 'TAIGA owned MIME boundary ' + name}
            if declares_handler:
                manifest['mime_types_handler'] = {
                    'application/pdf': {'handler_url': 'handler.html', 'can_embed': True}}
            (package / 'manifest.json').write_text(json.dumps(manifest))
            (package / 'handler.html').write_text(
                '<!doctype html><title>TAIGA owned MIME boundary</title>')
            extension = command('cdp', {
                'tab': driver, 'method': 'Extensions.loadUnpacked',
                'params': {'path': str(package)}})['id']
            assert any(row['id'] == extension and row['enabled']
                       for row in command('extensions', {})['extensions'])
            tab = command('open', {'url': f'chrome-extension://{extension}/handler.html'})['id']
            tabs.append(tab)

            def evaluate(expression):
                return command('evaluate', {'tab': tab, 'expression': expression})

            wait_for(lambda: evaluate('document.title === "TAIGA owned MIME boundary"'))
            row = evaluate('''(() => ({
              extensionID: chrome.runtime.id,
              publicAPI: typeof chrome.mimeHandler?.getStreamInfo === 'function',
              privateAPI: typeof chrome.mimeHandlerPrivate !== 'undefined'
            }))()''')
            assert row['extensionID'] == extension, 'Probe did not run in the owned extension'
            row['case'] = name
            cases.append(row)
            assert row['publicAPI'] is declares_handler, 'Public MIME API permission is incorrect'
            if declares_handler:
                options = evaluate('''(async () => {
                  const api = chrome.mimeHandler, mime = 'application/pdf';
                  const before = await api.getMimeHandlerOptions(mime);
                  await api.setMimeHandlerOptions(mime, {enabled: false});
                  const disabled = await api.getMimeHandlerOptions(mime);
                  await api.setMimeHandlerOptions(mime, {enabled: true});
                  const enabled = await api.getMimeHandlerOptions(mime);
                  return {before: before.enabled, disabled: disabled.enabled, enabled: enabled.enabled};
                })()''')
                row['options'] = options
                assert options == {'before': True, 'disabled': False, 'enabled': True}, \
                    'Public MIME API options did not round-trip through the native browser'
        assert all(row['privateAPI'] is False for row in cases), \
            'An unallowlisted extension can access mimeHandlerPrivate'
        return cases
    finally:
        for tab in reversed(tabs):
            command('close', {'tab': tab})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    app = inspect_app(args.app)
    report = {'complete': False, 'build': app.build,
              'frameworkSHA256': app.engine['frameworkSHA256'],
              'chromiumVersion': app.engine['chromiumVersion'],
              'personalProfileTouched': False, 'privateAPIInvoked': False,
              'ownedExtensionsOnly': True, 'cases': []}
    try:
        with TemporaryDirectory(prefix='taiga-mime-boundary-') as temporary:
            with native_test_profile(args.app) as (command, _restart):
                check(command, Path(temporary), report['cases'])
        report.update(complete=True, cleanNativeExit=True, disposableProfileRemoved=True)
    except BaseException as error:
        report['failure'] = type(error).__name__ + ': ' + str(error)
        raise
    finally:
        args.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report))


if __name__ == '__main__':
    main()
