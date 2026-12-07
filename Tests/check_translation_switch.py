"""Check that a signed TAIGA Development resumes installed-language work across tab switches."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread
from time import monotonic, sleep

from check_webrtc import native_command

ENGLISH = ('The researchers measured the temperature of water in the mountain river '
           'at several different locations throughout the winter.')
FRENCH = 'Les chercheurs ont mesuré la température de l’eau de la rivière à différents endroits pendant tout l’hiver.'
ARABIC = 'تتغير درجة حرارة المياه في هذا النهر الجبلي خلال الفصول الأربعة. هذا النص جزء من صفحة اختبار محلية.'
COUNT = 90
SHADOW = '''<aside id="keep" translate="no"><p>Do not translate this text.</p></aside>
<div id="component"></div><script>
const root = document.querySelector('#component').attachShadow({mode: 'open'});
root.innerHTML = '<section id="nested"></section><section id="excluded" translate="no"></section>' +
  '<section id="editor" contenteditable="true">Keep this draft intact.</section>';
const nested = root.querySelector('#nested').attachShadow({mode: 'open'});
nested.innerHTML = '<p lang="en">The museum is closed on Monday.</p>';
const excluded = root.querySelector('#excluded').attachShadow({mode: 'open'});
excluded.innerHTML = '<p lang="en">Keep this part in the original language.</p>';
</script>'''


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == '/manual':
            markup = ''.join(f'<p class="batch" lang="en">{ENGLISH} {n}</p>' for n in range(COUNT))
        elif self.path == '/mixed':
            markup = f'<p id="intro" lang="en">{ENGLISH}</p><main id="new"></main>'
        elif self.path == '/waiting':
            markup = f'<p id="waiting" lang="ar">{ARABIC}</p>'
        elif self.path == '/parent':
            markup = '<iframe src="/manual"></iframe>'
        elif self.path == '/shadow':
            markup = SHADOW
        else:
            self.send_error(404)
            return
        body = ('<!doctype html><meta charset="utf-8">' + markup).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def until(condition, error, timeout=25):
    deadline = monotonic() + timeout
    while monotonic() < deadline:
        try:
            if condition():
                return
        except RuntimeError:
            pass
        sleep(.08)
    raise AssertionError(error)


def check_shadow(command, base):
    command('settings', {'autoTranslate': True})
    tab = command('open', {'url': base + '/shadow'})['id']

    def evaluate(expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def translation(operation):
        return command('translate', {'tab': tab, 'operation': operation})

    root = 'document.querySelector("#component").shadowRoot'
    nested = f'{root}.querySelector("#nested").shadowRoot'
    paragraph = f'{nested}.querySelector("p")'
    excluded = f'{root}.querySelector("#excluded").shadowRoot.querySelector("p")'
    replacement = 'The shop closes early on Friday.'
    added = 'The train departs at noon.'
    skipped = 'Keep this part in the original language.'
    until(lambda: evaluate(f'/[а-яё]/iu.test({paragraph}.textContent)') and not translation('status')['translating'],
          'Initial translation inside the nested component did not finish')
    assert evaluate(f'{excluded}.textContent') == skipped

    def cdp(method, params=None):
        return command('cdp', {'tab': tab, 'method': method, 'params': params or {}})

    frame = cdp('Page.getFrameTree')['frameTree']['frame']['id']
    context = cdp('Page.createIsolatedWorld', {'frameId': frame, 'worldName': 'TAIGA Translation'})['executionContextId']

    def evaluate_translation(expression):
        result = cdp('Runtime.evaluate', {'contextId': context, 'returnByValue': True,
                                          'awaitPromise': True, 'expression': expression})
        assert 'exceptionDetails' not in result, result.get('exceptionDetails')
        return result['result']['value']

    def dirty():
        return evaluate_translation('__taigaPageTranslation.status().dirty')

    assert not dirty()
    ignored_changes = evaluate_translation('''(async () => {
      document.querySelector('#keep p').firstChild.nodeValue += ' Updated.';
      const editor = document.querySelector('#component').shadowRoot.querySelector('#editor');
      editor.append(document.createElement('br'), ' Unsaved text.');
      await Promise.resolve();
      return __taigaPageTranslation.status().dirty;
    })()''')
    assert not ignored_changes, 'Typing or updating excluded text scheduled a page scan'
    assert evaluate(f'{excluded}.firstChild.nodeValue += " Thank you."; true')
    assert not dirty(), 'Excluded component text scheduled a translation scan'
    assert evaluate(f'{paragraph}.firstChild.nodeValue = {json.dumps(replacement)}; true')
    until(lambda: evaluate(f'/[а-яё]/iu.test({paragraph}.textContent)') and not translation('status')['translating'],
          'Updated text inside the nested component stayed in English', timeout=10)

    assert evaluate(f'''(() => {{
      const next = document.createElement('section');
      next.id = 'new-component';
      next.attachShadow({{mode: 'open'}}).innerHTML = '<p lang="en">{added}</p>';
      {nested}.append(next);
      return true;
    }})()''')
    new_paragraph = f'{nested}.querySelector("#new-component").shadowRoot.querySelector("p")'
    until(lambda: evaluate(f'/[а-яё]/iu.test({new_paragraph}.textContent)') and not translation('status')['translating'],
          'Inserted component text stayed in English')
    protected_draft = evaluate_translation(f'''(() => {{
      const editor = document.createElement('p');
      editor.id = 'late-editor';
      editor.lang = 'en';
      editor.textContent = 'Protect this text once editing starts.';
      {nested}.append(editor);
      const snapshot = __taigaPageTranslation.scan();
      const entry = snapshot.nodes.find(node => node.text === editor.textContent);
      if (!entry) throw new Error('The draft was not offered for translation before editing');
      {root}.querySelector('#editor').append(editor);
      const result = __taigaPageTranslation.apply(snapshot.token, {{[entry.id]: 'Текст был заменён.'}});
      return {{applied: result.applied, text: editor.textContent}};
    }})()''')
    assert protected_draft == {'applied': 0, 'text': 'Protect this text once editing starts.'}
    translation('original')
    assert evaluate(f'[{paragraph}.textContent, {new_paragraph}.textContent, {excluded}.textContent]') == [
        replacement, added, skipped + ' Thank you.']
    assert evaluate(f'{paragraph}.firstChild.nodeValue += " See you soon."; true')
    assert not dirty()
    assert command('geometry', {})['keychainUIBlocked'] and not command('geometry', {})['modalWindow']
    return {'initialAndChangedText': True, 'insertedComponent': True, 'excludedComponentIgnored': True,
            'excludedEditsDoNotRescan': True, 'lateEditableMovePreserved': True,
            'exactOriginalAndObserverStopped': True}


def check(command, base, missing_arabic):
    def status(tab, operation='status'):
        return command('translate', {'tab': tab, 'operation': operation})

    def evaluate(tab, expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def text(tab, selector):
        return evaluate(tab, f'document.querySelector({json.dumps(selector)})?.textContent ?? ""')

    def translated_count(tab):
        return evaluate(tab, 'Array.from(document.querySelectorAll(".batch"))'
                             '.filter(p => /[а-яё]/iu.test(p.textContent)).length')

    def assert_no_modal():
        geometry = command('geometry', {})
        assert not geometry['sheet'] and not geometry['modalWindow']
        assert geometry['keychainUIBlocked']

    command('settings', {'autoTranslate': False})
    guard = command('open', {'url': base + ('/waiting' if missing_arabic else '/mixed')})['id']
    if missing_arabic:
        until(lambda: text(guard, '#waiting') == ARABIC, 'Arabic fixture did not load')
        assert 'языковой пакет' in status(guard, 'translate')['message']
    else:
        until(lambda: text(guard, '#intro') == ENGLISH, 'Guard fixture did not load')
    assert_no_modal()

    def switch_away(tab):
        assert command('activate', {'tab': guard})['id'] == guard
        assert not status(tab)['translating'] and translated_count(tab) < COUNT
        if missing_arabic:
            assert text(guard, '#waiting') == ARABIC
            assert 'языковой пакет' in status(guard)['message']
        else:
            assert text(guard, '#intro') == ENGLISH
        assert_no_modal()
        command('activate', {'tab': tab})

    manual = command('open', {'url': base + '/manual'})['id']
    until(lambda: evaluate(manual, 'document.querySelectorAll(".batch").length') == COUNT,
          'Manual fixture did not load')
    assert status(manual, 'translate')['translating'], 'Install the English-to-Russian language pack'
    switch_away(manual)
    until(lambda: translated_count(manual) == COUNT and not status(manual)['translating'],
          'Manual translation did not resume')

    mixed = command('open', {'url': base + '/mixed'})['id']
    until(lambda: text(mixed, '#intro') == ENGLISH, 'Dynamic fixture did not load')
    status(mixed, 'translate')
    until(lambda: status(mixed)['translated'] and not status(mixed)['translating'],
          'Initial English translation did not finish')
    translated_intro = text(mixed, '#intro')
    assert translated_intro != ENGLISH
    expression = f'''(() => {{
      const parent = document.getElementById("new");
      for (let i = 0; i < {COUNT}; i++) {{
        const paragraph = document.createElement("p");
        paragraph.className = "batch";
        paragraph.lang = "fr";
        paragraph.textContent = {json.dumps(FRENCH)} + " " + i;
        parent.append(paragraph);
      }}
      return true;
    }})()'''
    assert evaluate(mixed, expression) is True
    until(lambda: status(mixed)['translating'], 'Dynamic translation did not start')
    switch_away(mixed)
    until(lambda: translated_count(mixed) == COUNT and not status(mixed)['translating'],
          'Dynamic translation did not resume. Check that French-to-Russian is installed')
    assert text(mixed, '#intro') == translated_intro
    status(mixed, 'original')
    until(lambda: text(mixed, '#intro') == ENGLISH and translated_count(mixed) == 0,
          'Original text was not restored')
    command('activate', {'tab': guard})
    command('activate', {'tab': mixed})
    sleep(2.5)
    assert translated_count(mixed) == 0 and text(mixed, '#intro') == ENGLISH
    assert_no_modal()

    parent = command('open', {'url': base + '/parent'})['id']
    frame = 'document.querySelector("iframe")'
    document = f'{frame}?.contentDocument'
    until(lambda: evaluate(parent, f'{document}?.querySelectorAll(".batch").length ?? 0') == COUNT,
          'Child fixture did not load')
    assert status(parent, 'translate')['translating']
    assert evaluate(parent, f'{frame}.src = "/mixed"; true')
    intro = f'{document}?.querySelector("#intro")?.textContent ?? ""'
    until(lambda: evaluate(parent, intro) == ENGLISH, 'Child document did not change')
    sleep(4)
    assert not status(parent)['translating'] and evaluate(parent, intro) == ENGLISH
    shadow = check_shadow(command, base)
    return {'build': int(command('status', {})['build']), 'manualResumed': COUNT,
            'dynamicResumed': COUNT, 'originalStaysOriginal': True,
            'missingArabicStayedModalFree': missing_arabic, 'childNavigationCancels': True,
            'openShadowComponents': shadow}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--missing-arabic', action='store_true',
                        help='Also check a supported, uninstalled Arabic-to-Russian pack')
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with native_command(args.app) as command:
                command('window', {'focus': True})
                result = check(command, f'http://127.0.0.1:{server.server_port}', args.missing_arabic)
        finally:
            server.shutdown()
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))


if __name__ == '__main__':
    main()
