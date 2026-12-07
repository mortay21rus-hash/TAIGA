import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';

const source = await readFile(new URL('../Resources/VOT/taiga-preferences.js', import.meta.url), 'utf8');
const {initializeManualVideoTranslation} = await import('data:text/javascript;base64,' + Buffer.from(source).toString('base64'));
function storage(initial, failFirstWrite = false) {
  const state = {...initial};
  let fail = failFirstWrite;
  return {state, async get(defaults) { return {...defaults, ...state}; }, async set(patch) {
    if (fail) { fail = false; throw new Error('owned storage write failed'); }
    Object.assign(state, patch);
  }};
}
const existing = storage({autoTranslate:true, useLivelyVoice:true, oauthToken:'owned-fixture-token', responseLanguage:'ru'});
await initializeManualVideoTranslation(existing);
assert.equal(existing.state.autoTranslate, false);
assert.equal(existing.state.useLivelyVoice, true);
assert.equal(existing.state.oauthToken, 'owned-fixture-token');
assert.equal(existing.state.responseLanguage, 'ru');
const fresh = storage({});
await initializeManualVideoTranslation(fresh);
assert.equal(fresh.state.autoTranslate, false);
const explicit = storage({autoTranslate:true, taigaManualVideoPreferenceVersion:1});
await initializeManualVideoTranslation(explicit);
assert.equal(explicit.state.autoTranslate, true, 'a later explicit user choice is not reset on each startup');
const failed = storage({autoTranslate:true}, true);
await assert.rejects(initializeManualVideoTranslation(failed), /owned storage write failed/);
await initializeManualVideoTranslation(failed);
assert.equal(failed.state.autoTranslate, false, 'a failed write remains retryable');
const parallel = storage({autoTranslate:true, useLivelyVoice:true});
await Promise.all([initializeManualVideoTranslation(parallel), initializeManualVideoTranslation(parallel)]);
assert.equal(parallel.state.autoTranslate, false);
assert.equal(parallel.state.useLivelyVoice, true);
console.log('PASS manual video preference migration, preserved auth/voice, explicit choice and retry');
