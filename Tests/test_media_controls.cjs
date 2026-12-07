const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const script = fs.readFileSync(require('node:path').join(__dirname, '../Resources/media-controls.js'), 'utf8');
const attributes = new Map();
const media = { isConnected: true, readyState: 4, paused: true, ended: false, currentTime: 25, duration: 60, volume: 1, muted: false, playbackRate: 1, tagName: 'VIDEO',
 seekable: { length: 1, start: () => 0, end: () => 60 },
 getAttribute: name => attributes.get(name) ?? null, hasAttribute: name => attributes.has(name),
 setAttribute: (name, value) => attributes.set(name, value), removeAttribute: name => attributes.delete(name),
 play: async function () { this.paused = false; }, pause: function () { this.paused = true; } };
const child = { querySelectorAll: selector => selector === 'audio,video' ? [media] : [] };
const context = vm.createContext({ crypto: require('node:crypto').webcrypto, navigator: { mediaSession: { metadata: { title: 'Запись', artist: 'Автор' } } },
 document: { title: 'Page', querySelectorAll: selector => selector === '*' ? [{ shadowRoot: child }] : [] } });
const command = input => vm.runInContext(`(${script})(${JSON.stringify(input)})`, context);
(async () => {
 const rows = await command({ operation: 'list' }); assert.equal(rows.length, 1); assert.equal(rows[0].title, 'Запись');
 const key = rows[0].key; assert.equal((await command({ operation: 'list' }))[0].key, key);
 await command({ operation: 'play', key }); assert.equal(media.paused, false);
 await command({ operation: 'pause', key }); assert.equal(media.paused, true);
 await command({ operation: 'seek', key, value: 600 }); assert.equal(media.currentTime, 60);
 await command({ operation: 'seek', key, value: -600 }); assert.equal(media.currentTime, 0);
 await command({ operation: 'rate', key, value: 1.5 }); assert.equal(media.playbackRate, 1.5);
 await command({ operation: 'mute', key, value: true }); assert.equal(media.muted, true);
 assert.equal((await command({ operation: 'list' }))[0].muted, true);
 await command({ operation: 'mute', key, value: false }); assert.equal(media.muted, false);
 assert.equal(attributes.has('data-taiga-player-muted'), false);
 media.seekable.length = 0; await assert.rejects(command({ operation: 'seek', key, value: 10 }));
 media.duration = Infinity; await assert.rejects(command({ operation: 'seek', key, value: 10 }));
 media.isConnected = false; await assert.rejects(command({ operation: 'play', key }));
 child.querySelectorAll = () => [];
 assert.equal((await command({ operation: 'list' })).length, 0);
 console.log('Media controls: shadow media, stable identity, playback, seek bounds, live stream and detached player passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
