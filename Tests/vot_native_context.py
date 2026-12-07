"""Find the actual VOT extension world without granting test-host permissions."""
import json
import time


def extension_context(command, tab, extension):
    main_frame = command('cdp', {'tab': tab, 'method': 'Page.getFrameTree'})['frameTree']['frame']['id']
    command('events', {'tab': tab, 'start': True, 'clear': True})
    command('cdp', {'tab': tab, 'method': 'Runtime.disable'})
    command('cdp', {'tab': tab, 'method': 'Runtime.enable'})
    checked = set()
    diagnostics = []
    for _ in range(100):
        entries = command('events', {'tab': tab})
        contexts = [entry.get('params', {}).get('context', {}) for entry in entries if entry.get('method') == 'Runtime.executionContextCreated']
        for context in contexts:
            if context.get('auxData', {}).get('frameId') != main_frame: continue
            identifier = context.get('id')
            if not isinstance(identifier, int) or identifier in checked: continue
            checked.add(identifier)
            result = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {'contextId': identifier, 'expression': "typeof chrome!=='undefined'&&chrome.runtime?.id===" + json.dumps(extension) + "&&typeof GM!=='undefined'&&typeof GM.getValue==='function'&&Boolean(globalThis[Symbol.for('taiga.vot.privateBridge')])", 'returnByValue': True}})
            if result.get('result', {}).get('value') is True: return identifier
            state = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {'contextId': identifier, 'expression': "({extension:typeof chrome!=='undefined'?chrome.runtime?.id:null,gm:typeof GM!=='undefined'?typeof GM.getValue:'undefined',privateBus:Boolean(globalThis[Symbol.for('taiga.vot.privateBridge')])})", 'returnByValue': True}})
            diagnostics.append({'id': identifier, 'name': context.get('name'), 'state': state.get('result', {}).get('value')})
        time.sleep(.05)
    raise TimeoutError('Actual private VOT extension world was not found: ' + json.dumps(diagnostics))


def evaluate_isolated(command, tab, context, body):
    result = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {'contextId': context, 'expression': '(async()=>{' + body + '})()', 'awaitPromise': True, 'returnByValue': True}})
    if result.get('exceptionDetails'): raise RuntimeError('Owned isolated-world operation failed; no page data exported')
    return result.get('result', {}).get('value')
