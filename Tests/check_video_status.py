"""Check VOT status through native Development MCP without real video or credentials."""
import argparse
import importlib.util
import json
import os
import pathlib
import time
from urllib.parse import quote

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--report', type=pathlib.Path)
args = parser.parse_args()
source = pathlib.Path(__file__).resolve().parents[1]
expected = (pathlib.Path.home() / 'Library/Application Support/TAIGA Development/control.json').resolve()
control = pathlib.Path(os.environ.get('TAIGA_CONTROL_FILE', str(expected))).resolve()
if control != expected:
    raise SystemExit('Run only against the isolated TAIGA Development control file')
os.environ['TAIGA_CONTROL_FILE'] = str(control)
spec = importlib.util.spec_from_file_location('taiga_mcp', source / 'Scripts/taiga_mcp.py')
client = importlib.util.module_from_spec(spec)
spec.loader.exec_module(client)
c = client.command
assert c('status', {})['profile'] == 'agent', 'Use the isolated agent profile'
baseline = {k: c(k, {}) for k in ['tabs', 'settings', 'extensions']}
original = next(t['id'] for t in baseline['tabs'] if t['active'])
owned = None
report = {'scope': 'Synthetic overlay contract, not real dubbing acceptance', 'cases': {}}
try:
    owned = c('open', {'url': 'data:text/html,' + quote('<title>TAIGA video status contract</title>')})['id']
    for _ in range(100):
        if c('evaluate', {'tab': owned, 'expression': 'document.title === "TAIGA video status contract"'}):
            break
        time.sleep(.05)
    else:
        raise TimeoutError('Owned fixture did not load')
    # These literal DOM shapes represent VOT's expanded and icon-only layouts.
    cases = [
        ('rutube-countdown', '<div class="vot-segmented-button" data-status="error" data-loading="true"><button class="vot-translate-button">Перевод займёт около минуты</button></div>', 'Перевод займёт около минуты', None, 'processing'),
        ('settled-error', '<div class="vot-segmented-button" data-status="error" data-loading="false"><button class="vot-translate-button">Ошибка перевода</button></div>', 'Ошибка перевода', None, 'failed'),
        ('icon-only', '<vot-block class="vot-segmented-button" data-status="success" data-loading="false"><vot-block class="vot-translate-button" aria-label="Живые голоса"><svg></svg></vot-block></vot-block>', 'Живые голоса', True, 'translated'),
        ('expanded', '<div class="vot-segmented-button" data-status="success" data-loading="false"><button class="vot-translate-button">Живые голоса</button></div>', 'Живые голоса', True, 'translated'),
        ('accessible-label', '<div class="vot-segmented-button" data-status="success"><button class="vot-translate-button" aria-label="Живые голоса">Icon</button>Other menu</div>', 'Живые голоса', True, 'translated'),
        ('ready', '<div class="vot-segmented-button" data-status="ready"><button class="vot-translate-button" aria-label="Живые голоса"></button></div>', 'Живые голоса', None, 'ready'),
        ('unknown-voice', '<div class="vot-segmented-button" data-status="success"><button class="vot-translate-button" aria-label="Перевод"></button></div>', 'Перевод', None, 'translated'),
    ]
    for name, html, message, voice, phase in cases:
        js = '(()=>{document.body.replaceChildren();const h=document.createElement("vot-shadow-host");h.attachShadow({mode:"open"}).innerHTML=' + json.dumps(html) + ';document.body.append(h);return true})()'
        c('evaluate', {'tab': owned, 'expression': js})
        state = c('video_translation', {'operation': 'status'})
        passed = state.get('message') == message and state.get('liveVoice') is voice and state.get('phase') == phase
        if name == 'rutube-countdown':
            passed = passed and state.get('status') == 'error' and state.get('loading') == 'true'
        report['cases'][name] = {'state': state, 'passed': passed}
        assert passed, name + ': native MCP returned an unexpected translation state'
finally:
    if owned:
        c('close', {'tab': owned})
        for _ in range(100):
            if not any(t['id'] == owned for t in c('tabs', {})):
                break
            time.sleep(.05)
    c('activate', {'tab': original})
    after = c('tabs', {})
    report['originalIDsURLsOrderPreserved'] = [(t['id'], t['url']) for t in after] == [(t['id'], t['url']) for t in baseline['tabs']]
    report['selectionRestored'] = next(t['id'] for t in after if t['active']) == original
    report['settingsPreserved'] = c('settings', {}) == baseline['settings']
    report['extensionsPreserved'] = c('extensions', {}) == baseline['extensions']
    if args.report:
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(report, ensure_ascii=False, indent=2))
assert all(report[k] for k in ['originalIDsURLsOrderPreserved', 'selectionRestored', 'settingsPreserved', 'extensionsPreserved'])
