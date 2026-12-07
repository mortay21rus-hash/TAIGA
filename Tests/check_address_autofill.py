"""Native address popup after MCP focus, using only a disposable synthetic profile.

An optional official extension directory exercises its unchanged settings UI;
no personal extension storage, native-host manifest or credentials are copied.
"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
from threading import Thread
import time

from check_webrtc import native_test_profile, wait_for
from taiga_update import write_json

APPLE = 'pejdijmoenmkgeppbflobdenhhabjlaj'
EXPECTED = {'name': 'TAIGA Autofill Fixture', 'email': 'fixture@example.invalid',
            'street': '1 Test Street', 'city': 'Mountain View', 'state': 'CA',
            'zip': '94043', 'country': 'US'}
PREFERENCES = {'autofill.profile_enabled': True,
               'autofill.credit_card_enabled': False,
               'credentials_enable_service': False,
               'credentials_enable_autosignin': False}


class AddressForm(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = b'''<!doctype html><html lang="ru" translate="no"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>TAIGA owned address form</title>
        <style>body{font:18px system-ui;margin:32px}label{display:block;margin:10px}
        input{display:block;width:270px;font:inherit}</style>
        <form autocomplete="on"><label>Name<input id="name" name="name" autocomplete="name"></label>
        <label>Email<input id="email" name="email" type="email" autocomplete="email"></label>
        <label>Street<input id="street" name="street" autocomplete="street-address"></label>
        <label>City<input id="city" name="city" autocomplete="address-level2"></label>
        <label>State<input id="state" name="state" autocomplete="address-level1"></label>
        <label>Postal code<input id="zip" name="zip" autocomplete="postal-code"></label>
        <label>Country<select id="country" name="country" autocomplete="country">
        <option value="">Choose</option><option value="US">United States</option></select></label></form>'''
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)


def exercise(app, official, proof, *, foreground=True):
    with TemporaryDirectory(prefix='taiga-address-package-') as temporary:
        package = Path(temporary).resolve() / 'extension'
        if official:
            manifest = json.loads((official / 'manifest.json').read_bytes())
            assert manifest['manifest_version'] == 3 and manifest.get('key')
            shutil.copytree(official, package)
        with ThreadingHTTPServer(('127.0.0.1', 0), AddressForm) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                with native_test_profile(app, foreground=foreground) as (c, restart):
                    proof['build'] = c('status', {})['build']
                    c('settings', {'autoTranslate': False})

                    def evaluate(tab, expression):
                        result = c('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
                            'expression': expression, 'awaitPromise': True, 'returnByValue': True}})
                        if 'exceptionDetails' in result:
                            raise RuntimeError(result['exceptionDetails'].get('exception', {}).get(
                                'description', 'Owned WebUI evaluation failed'))
                        return result['result'].get('value')

                    def settings():
                        tab = c('open', {'url': 'chrome://settings/addresses'})['id']
                        wait_for(lambda: evaluate(tab, '!!chrome?.settingsPrivate && !!chrome?.autofillPrivate'))
                        return tab

                    def preferences(tab):
                        return evaluate(tab, '''(async()=>{const out={};
                          for(const key of ''' + json.dumps(list(PREFERENCES)) + '''){
                            const p=await new Promise(resolve=>chrome.settingsPrivate.getPref(key,resolve));
                            out[key]={value:p?.value,controlledBy:p?.controlledBy};
                          }return out;})()''')

                    tab = settings()
                    assert evaluate(tab, 'new Promise(resolve=>chrome.autofillPrivate.getAddressList(x=>resolve(x.length)))') == 0
                    address = {'fields': [{'type': key, 'value': value} for key, value in {
                        'NAME_FULL': EXPECTED['name'], 'EMAIL_ADDRESS': EXPECTED['email'],
                        'ADDRESS_HOME_STREET_ADDRESS': EXPECTED['street'],
                        'ADDRESS_HOME_CITY': EXPECTED['city'], 'ADDRESS_HOME_STATE': EXPECTED['state'],
                        'ADDRESS_HOME_ZIP': EXPECTED['zip'], 'ADDRESS_HOME_COUNTRY': EXPECTED['country']}.items()]}
                    assert evaluate(tab, 'chrome.autofillPrivate.saveAddress(' + json.dumps(address) + ');true')
                    wait_for(lambda: evaluate(tab, 'new Promise(resolve=>chrome.autofillPrivate.getAddressList(x=>resolve(x.length===1)))'))

                    if official:
                        identifier = c('cdp', {'tab': tab, 'method': 'Extensions.loadUnpacked',
                                               'params': {'path': str(package)}})['id']
                        assert identifier == APPLE
                        options = c('open', {'url': f'chrome-extension://{APPLE}/settings.html'})['id']
                        selector = '#allow-extention-to-control-autofill-checkbox'
                        wait_for(lambda: evaluate(options, f'!!document.querySelector({json.dumps(selector)})?.checked'))
                        wait_for(lambda: all(preferences(tab)[key].get('controlledBy') == 'EXTENSION'
                                            and preferences(tab)[key]['value'] is False
                                            for key in list(PREFERENCES)[:3]))
                        assert evaluate(options, f'document.querySelector({json.dumps(selector)}).click();true')
                        wait_for(lambda: all(p.get('controlledBy') != 'EXTENSION' for p in preferences(tab).values()))
                        proof['officialSettingReleasedAutofill'] = True

                    for key, value in PREFERENCES.items():
                        assert evaluate(tab, 'new Promise(resolve=>chrome.settingsPrivate.setPref(' +
                                        json.dumps(key) + ',' + json.dumps(value) + ',"",resolve))')
                    restart()
                    tab = settings()
                    assert {k: v['value'] for k, v in preferences(tab).items()} == PREFERENCES
                    assert evaluate(tab, 'new Promise(resolve=>chrome.autofillPrivate.getAddressList(x=>resolve(x.length)))') == 1
                    proof['nativeAddressAndPreferencesSurviveRestart'] = True
                    if official:
                        options = c('open', {'url': f'chrome-extension://{APPLE}/settings.html'})['id']
                        wait_for(lambda: evaluate(options, 'document.readyState==="complete" && !!document.querySelector("#allow-extention-to-control-autofill-checkbox")'))
                        assert evaluate(options, '''({controlsBrowser:document.querySelector('#allow-extention-to-control-autofill-checkbox').checked,
                            inlinePasswords:document.querySelector('#enable-inpage-autofill-checkbox').checked})''') == {
                                'controlsBrowser': False, 'inlinePasswords': True}
                        proof['officialChoiceAndInlinePasswordsPreserved'] = True

                    def fill(target):
                        wait_for(lambda: evaluate(target, 'document.title==="TAIGA owned address form"'))
                        def focus_sample():
                            g = c('geometry', {'diagnostics': True})
                            return {'active': g['appActive'], 'keyMain': g['key'],
                                'keyWidths': [w['frame']['width'] for w in g['nativeWindows'] if w['key']]}
                        step = {'miniPage': evaluate(target, 'location.search==="?mini=1"'), 'before': focus_sample()}
                        c('window', {'focus': True})
                        step['after'] = focus_sample()
                        proof.setdefault('focusSteps', []).append(step)
                        wait_for(lambda: evaluate(target, 'document.visibilityState==="visible"'))
                        point = evaluate(target, '''(()=>{const r=document.querySelector('#name').getBoundingClientRect();
                            return{x:r.x+r.width/2,y:r.y+r.height/2};})()''')
                        for kind in ['mousePressed', 'mouseReleased']:
                            c('cdp', {'tab': target, 'method': 'Input.dispatchMouseEvent', 'params': {
                                'type': kind, 'button': 'left', 'buttons': 1 if kind == 'mousePressed' else 0,
                                'clickCount': 1, **point}})
                        step['clicked'] = focus_sample()
                        c('cdp', {'tab': target, 'method': 'Input.insertText', 'params': {'text': 'TA'}})
                        step['typed'] = focus_sample()
                        for key, virtual, native in [('ArrowDown', 40, 125), ('Enter', 13, 36)]:
                            time.sleep(.4)
                            for kind in ['rawKeyDown', 'keyUp']:
                                c('cdp', {'tab': target, 'method': 'Input.dispatchKeyEvent', 'params': {
                                    'type': kind, 'key': key, 'code': key, 'windowsVirtualKeyCode': virtual,
                                    'nativeVirtualKeyCode': native}})
                            step[key] = focus_sample()
                        time.sleep(.4)
                        fields = evaluate(target, 'Object.fromEntries([...document.querySelectorAll("input,select")].map(e=>[e.id,e.value]))')
                        if fields != EXPECTED:
                            g = c('geometry', {'diagnostics': True})
                            proof['failedFocus'] = {'target': target, 'active': g['appActive'],
                                'keyWindows': [{k: w[k] for k in ['number', 'parent', 'key', 'main', 'ownedSurface', 'frame', 'class']}
                                               for w in g['nativeWindows'] if w['key']],
                                'pageHasFocus': evaluate(target, 'document.hasFocus()')}
                            proof['popupHiding'] = c('cdp', {'tab': target, 'method': 'Browser.getHistograms',
                                                          'params': {'query': 'Autofill.PopupHidingReason.Address'}})
                            raise AssertionError('MCP window focus prevented native seven-field address filling')
                        focused = c('geometry', {'diagnostics': True})
                        assert focused['appActive'] and any(w['key'] and w['ownedSurface']
                                                           for w in focused['nativeWindows'])

                    url = f'http://127.0.0.1:{server.server_port}/'
                    target = c('open', {'url': url})['id']
                    fill(target)
                    proof['tabAfterWindowFocus'] = True
                    c('cdp', {'tab': target, 'method': 'Runtime.evaluate', 'params': {
                        'expression': 'setTimeout(()=>alert("TAIGA owned native focus dialog"),0);true',
                        'returnByValue': True}})
                    def owned_dialog():
                        geometry = c('geometry', {'diagnostics': True})
                        parents = {w['number'] for w in geometry['nativeWindows'] if w['ownedSurface']}
                        return next((w['number'] for w in geometry['nativeWindows']
                                     if w['key'] and w['visible'] and w['parent'] in parents
                                     and not w['ownedSurface']), None)
                    dialog = wait_for(owned_dialog)
                    try:
                        c('window', {'focus': True})
                        assert owned_dialog() == dialog, 'MCP moved focus away from the page native dialog'
                    finally:
                        c('cdp', {'tab': target, 'method': 'Page.handleJavaScriptDialog', 'params': {'accept': True}})
                    proof['nativeChildDialogKeepsFocus'] = True
                    app_id = next(a['id'] for a in c('miniapps', {'operation': 'add', 'title': 'Owned address form',
                                                               'url': url + '?mini=1'})['apps'] if a['url'] == url + '?mini=1')
                    c('miniapps', {'operation': 'settings', 'showRail': True})
                    mini = c('miniapps', {'operation': 'open', 'id': app_id})
                    mini_target = next(a['tab'] for a in mini['apps'] if a['id'] == app_id)
                    fill(mini_target)
                    assert evaluate(target, 'document.querySelector("#name").value') == EXPECTED['name']
                    proof['miniAppAfterWindowFocus'] = True
                    c('miniapps', {'operation': 'close', 'id': app_id})
                    c('open', {'url': 'taiga://newtab'})
                    g = c('window', {'focus': True, 'diagnostics': True})
                    assert g['key'] and not any(w['key'] and w['ownedSurface'] for w in g['nativeWindows'])
                    proof['newTabKeepsNativeChromeFocus'] = True
                    assert g['keychainUIBlocked']
                    proof['syntheticDataOnly'] = True
                    proof['personalProfileTouched'] = False
            finally:
                server.shutdown()
                thread.join(timeout=3)
                assert not thread.is_alive()
    proof['complete'] = True


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--official-extension', type=Path)
    parser.add_argument('--background', action='store_true')
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    proof = {'complete': False}
    try:
        exercise(args.app, args.official_extension, proof, foreground=not args.background)
    finally:
        write_json(args.report, proof)
        print(json.dumps(proof))
