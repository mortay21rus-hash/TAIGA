"""Exercise site-specific automatic translation in the signed native browser."""
import argparse
from html import escape
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import time

from check_webrtc import native_test_profile, wait_for


ORIGINAL = 'The museum is closed on Mondays. Admission is free for children.'


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = (f'<!doctype html><html lang="en"><title>{escape(self.path)}</title>'
                f'<p id="owned">{ORIGINAL}</p>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def check(command, restart, port):
    def open_page(path, host='127.0.0.1'):
        tab = command('open', {'url': f'http://{host}:{port}{path}'})['id']
        wait_for(lambda: command('evaluate', {'tab': tab, 'expression': 'document.title'}) == path)
        return tab

    def translation(tab, operation='status', **fields):
        return command('cdp', {'tab': tab, 'method': 'TAIGA.translate',
                               'params': {'operation': operation, **fields}})

    def text(tab):
        return command('evaluate', {'tab': tab, 'expression': 'document.querySelector("#owned")?.textContent'})

    def translated(tab):
        def finished():
            state = translation(tab)
            return state['translated'] and not state['translating']

        wait_for(finished)
        assert text(tab) != ORIGINAL

    command('settings', {'autoTranslate': True})
    first = open_page('/first')
    translated(first)
    rule = translation(first, 'exclude_site')
    assert not rule['siteAutoTranslate'] and not rule['autoTranslateEnabled'] and text(first) == ORIGINAL

    second = open_page('/second')
    other = open_page('/other-host', 'localhost')
    translated(other)
    with TemporaryDirectory(prefix='taiga-translation-rules-') as directory:
        path = Path(directory) / 'Preferences'
        path.write_text(json.dumps({
            'translate_site_blocklist_with_time': {
                '127.0.0.1': '13371000000000000', 'localhost': '13371000000000000',
                'https://unwanted.test/path': '13371000000000000',
            },
            'translate_site_blacklist': ['LOCALHOST.'],
        }))

        def preview():
            return command('migration', {'operation': 'preview_translation_rules', 'path': str(path)})

        def apply(review):
            return command('migration', {'operation': 'import_translation_rules', 'previewID': review['previewID']})

        review = preview()
        assert review['additions'] == ['localhost'] and review['alreadyPresent'] == 1 and review['skipped'] == 1
        assert translation(other)['autoTranslateEnabled'] and text(other) != ORIGINAL
        assert translation(first, 'allow_site')['siteAutoTranslate']
        try:
            apply(review)
        except RuntimeError as error:
            assert 'заново' in str(error)
        else:
            raise AssertionError('The stale translation-rules preview applied')
        assert translation(other)['siteAutoTranslate']
        assert not translation(first, 'exclude_site')['siteAutoTranslate']
        assert apply(preview())['added'] == 1
        assert not translation(other)['autoTranslateEnabled'] and text(other) == ORIGINAL
        assert not translation(first)['siteAutoTranslate']
        repeat = preview()
        assert repeat['additions'] == [] and repeat['alreadyPresent'] == 2
        assert apply(repeat)['added'] == 0

    command('activate', {'tab': second})
    time.sleep(2.5)  # Allow the dynamic translation timer to visit the excluded page.
    assert text(second) == ORIGINAL
    assert not translation(second)['translating']
    translated_on_request = translation(second, 'translate', source='en')
    assert translated_on_request['source'] == 'en' and not translated_on_request['autoTranslateEnabled']
    translated(second)

    command('profile', {'profile': 'work'})
    wait_for(lambda: command('status', {})['profile'] == 'work')
    work_tab = open_page('/separate-profile', 'localhost')
    assert translation(work_tab)['autoTranslateEnabled']

    command('profile', {'profile': 'agent'})
    wait_for(lambda: command('status', {})['profile'] == 'agent')
    restart()
    imported_after_restart = open_page('/imported-after-restart', 'localhost')
    assert not translation(imported_after_restart)['autoTranslateEnabled'] and text(imported_after_restart) == ORIGINAL
    after_restart = open_page('/after-restart')
    assert not translation(after_restart)['autoTranslateEnabled']
    assert translation(after_restart, 'allow_site')['autoTranslateEnabled']
    translated(after_restart)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with native_test_profile(args.app, foreground=True) as (command, restart):
                check(command, restart, server.server_port)
                build = int(command('status', {})['build'])
        finally:
            server.shutdown()
            thread.join(timeout=2)
    result = {'build': build, 'originalRestored': True, 'sameHostStayedOriginal': True,
              'otherHostAutomaticallyTranslatedBeforeImport': True, 'manualTranslationWorked': True,
              'settingsImportedWithoutReplacingExistingRules': True, 'stalePreviewRejected': True,
              'repeatImportAddedZero': True, 'importedRuleSurvivedRestart': True,
              'separateProfileUnaffected': True, 'persistedAfterColdRestart': True,
              'automaticTranslationResumedAfterRemovingRule': True, 'cleanNativeExit': True}
    args.report.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))
