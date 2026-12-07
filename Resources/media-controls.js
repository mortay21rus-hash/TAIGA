(async function(command, translation) {
 'use strict';
 const state = globalThis.__taigaMediaControls ??= {
  elements: new Map(), keys: new WeakMap(), next: 0,
  originalMutes: new WeakMap(),
  documentKey: Array.from(crypto.getRandomValues(new Uint32Array(4)), value => value.toString(36)).join('-'),
 };
 const mutedAttribute = 'data-taiga-player-muted';
 function translationFor(element) {
  const overlay = translation?.forVideo(element);
  return overlay ? translation.describe(overlay) : null;
 }
 function containsDubbing(state) {
  return state?.phase === 'translated' || state?.phase === 'processing';
 }
 if (command.operation === 'list') {
  const found = [];
  function visit(root, depth = 0) {
   if (depth > 12 || found.length >= 64) return;
   for (const element of root.querySelectorAll('audio,video')) {
    if (element.readyState > 0 && found.length < 64) found.push(element);
   }
   for (const element of root.querySelectorAll('*')) {
    if (element.shadowRoot) visit(element.shadowRoot, depth + 1);
   }
  }
  visit(document);
  const active = new Set(found);
  for (const [key, element] of state.elements) if (!element.isConnected || !active.has(element)) state.elements.delete(key);
  const metadata = navigator.mediaSession?.metadata;
  return found.map(element => {
   let key = state.keys.get(element);
   if (!key) { key = state.documentKey + '-' + ++state.next; state.keys.set(element, key); }
   state.elements.set(key, element);
   const dubbing = translationFor(element);
   const muted = element.hasAttribute(mutedAttribute) || (!containsDubbing(dubbing) && element.muted);
   return { key, title: String(metadata?.title || element.getAttribute('aria-label') || document.title || '').slice(0, 300),
    artist: String(metadata?.artist || '').slice(0, 200), paused: element.paused, ended: element.ended,
    currentTime: Number.isFinite(element.currentTime) ? element.currentTime : 0,
    duration: Number.isFinite(element.duration) ? element.duration : null,
    canSeek: Number.isFinite(element.duration) && element.duration > 0 && [...Array(element.seekable.length)].some((_, i) => element.seekable.end(i) > element.seekable.start(i)),
    volume: element.volume, muted, rate: element.playbackRate, video: element.tagName === 'VIDEO',
    translationAvailable: dubbing !== null, translation: dubbing };
  });
 }
 const element = state.elements.get(command.key);
 if (!element?.isConnected) throw new Error('Этот проигрыватель уже закрыт. Обнови панель.');
 switch (command.operation) {
  case 'play': await element.play(); break;
  case 'pause': element.pause(); break;
  case 'mute': {
   if (element.tagName !== 'VIDEO') { element.muted = command.value; break; }
   if (command.value) {
    if (!state.originalMutes.has(element)) state.originalMutes.set(element, element.muted);
    element.setAttribute(mutedAttribute, '');
    element.muted = true;
   } else {
    element.removeAttribute(mutedAttribute);
    element.muted = containsDubbing(translationFor(element)) && state.originalMutes.get(element) === true;
    state.originalMutes.delete(element);
   }
   break;
  }
  case 'seek': {
   if (!Number.isFinite(element.duration) || element.duration <= 0) throw new Error('Перемотка этой трансляции недоступна');
   const ranges = [...Array(element.seekable.length)].map((_, i) => [element.seekable.start(i), element.seekable.end(i)]).filter(([start, end]) => end > start);
   if (!ranges.length) throw new Error('Этот файл пока не поддерживает перемотку');
   const target = Math.max(0, Math.min(element.duration, element.currentTime + command.value));
   const candidates = ranges.map(([start, end]) => Math.max(start, Math.min(end, target)));
   element.currentTime = candidates.reduce((a, b) => Math.abs(a - target) <= Math.abs(b - target) ? a : b); break;
  }
  case 'rate': element.playbackRate = command.value; break;
  default: throw new Error('Неизвестная команда проигрывателя');
 }
 const muted = element.hasAttribute(mutedAttribute) || (!containsDubbing(translationFor(element)) && element.muted);
 return { requested: true, paused: element.paused, muted, currentTime: element.currentTime, rate: element.playbackRate };
})
