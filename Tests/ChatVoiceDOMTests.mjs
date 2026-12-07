import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import assert from 'node:assert/strict';
const { parseHTML } = await import(process.env.TAIGA_DOM_MODULE ?? 'linkedom');
const script = readFileSync(fileURLToPath(new URL('../Resources/chatgpt-voice.js', import.meta.url)), 'utf8');
function page({ origin = 'https://chatgpt.com', draft = '', label = 'Начать голосовой разговор', extra = '', disabled = false, login = '', hideLogin = false } = {}) {
 const { window } = parseHTML(`<html><body><header>${login ? `<button ${hideLogin ? 'hidden' : ''}>${login}</button>` : ''}</header><div role="textbox" contenteditable="true">${draft}</div><form><button aria-label="Диктовать">Dictate</button><button aria-label="${label}" ${disabled ? 'disabled' : ''}>Voice</button>${extra}</form><output>unchanged</output></body></html>`);
 // linkedom supplies actual DOM/events/selectors; only browser layout is external.
 window.HTMLElement.prototype.getClientRects = function () { return this.hidden ? [] : [{ width: 20, height: 20 }]; };
 window.getComputedStyle = e => ({ display: e.hidden ? 'none' : 'block', visibility: 'visible' });
 window.location = new URL(origin); window.self = window; window.top = window;
 for (const b of window.document.querySelectorAll('button')) b.addEventListener('click', () => { window.document.querySelector('output').textContent = b.textContent; });
 const result = vm.runInNewContext(script, window);
 return { result, output: window.document.querySelector('output').textContent };
}
assert.deepEqual(page().result.status, 'clicked');
assert.equal(page().output, 'Voice');
for (const options of [{ origin: 'https://example.test' }, { draft: 'unfinished prompt' }, { label: 'Диктовать' }, { disabled: true }, { extra: '<button aria-label="Начать голосовой разговор">Another</button>' }]) {
 assert.equal(page(options).output, 'unchanged', JSON.stringify(options));
}
assert.equal(page({ draft: 'unfinished prompt' }).result.status, 'draft');
assert.equal(page({ origin: 'https://example.test' }).result.status, 'wrongOrigin');
assert.equal(page({ label: 'Start voice conversation' }).output, 'Voice');
const guest = page({ login: 'Войти', label: 'Начало диктовки', draft: 'saved draft' });
assert.equal(guest.result.status, 'login', 'A guest header reports login even if a draft is preserved');
assert.equal(guest.output, 'unchanged');
assert.equal(page({ login: 'Log in', label: 'Dictate' }).result.status, 'login');
assert.equal(page({ login: 'Войти', hideLogin: true, label: 'Начало диктовки' }).result.status, 'waiting');
assert.equal(page({ login: 'Войти', draft: 'unfinished prompt' }).result.status, 'draft');

console.log('PASS actual DOM voice control selection, no dictation/send, draft/origin/disabled/ambiguous safeguards');
