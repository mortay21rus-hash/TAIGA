(function () {
 'use strict';
 const selectedOverlay = Symbol.for('taiga.videoTranslation.selection');

 function readOverlay(host) {
  const root = host.shadowRoot;
  const control = root?.querySelector('.vot-segmented-button');
  return control ? {host, root, control} : null;
 }

 function visibleArea(video) {
  if (video.readyState < HTMLMediaElement.HAVE_CURRENT_DATA ||
      !video.checkVisibility({visibilityProperty: true, opacityProperty: true})) return 0;
  const rect = video.getBoundingClientRect();
  const width = Math.max(0, Math.min(innerWidth, rect.right) - Math.max(0, rect.left));
  const height = Math.max(0, Math.min(innerHeight, rect.bottom) - Math.max(0, rect.top));
  return width * height;
 }

 function playerFor(overlay) {
  const videos = Array.from(overlay.host.parentNode?.querySelectorAll('video') ?? [])
   .filter(video => video.readyState > 0);
  if (videos.length === 1) return videos[0];
  const visible = videos.filter(video => visibleArea(video) > 0);
  return visible.length === 1 ? visible[0] : null;
 }

 function forVideo(video) {
  if (video?.tagName !== 'VIDEO' || !video.isConnected) return null;
  for (let container = video.parentNode; container && container !== document; container = container.parentNode) {
   const overlays = Array.from(container.children ?? [])
    .filter(child => child.localName === 'vot-shadow-host')
    .map(readOverlay).filter(overlay => overlay && playerFor(overlay) === video);
   if (overlays.length) return overlays.length === 1 ? overlays[0] : null;
  }
  return null;
 }

 function overlaysInDocument() {
  const scopes = [document];
  const overlays = [];
  let remaining = 20000;
  for (const scope of scopes) {
   for (const host of scope.querySelectorAll('vot-shadow-host')) {
    const overlay = readOverlay(host);
    if (overlay) overlays.push(overlay);
   }
   const walker = document.createTreeWalker(scope, NodeFilter.SHOW_ELEMENT);
   let element;
   while (remaining > 0 && (element = walker.nextNode())) {
    remaining--;
    if (element.shadowRoot) scopes.push(element.shadowRoot);
   }
  }
  return overlays;
 }

 function describe(overlay) {
  const button = overlay.root.querySelector('.vot-translate-button');
  const message = (button?.getAttribute('aria-label') || overlay.control.textContent || '').slice(0, 400);
  const {status, loading} = overlay.control.dataset;
  const phase = loading === 'true' || status === 'loading' ? 'processing'
   : status === 'success' ? 'translated'
   : status === 'error' ? 'failed'
   : status === 'none' || status === 'ready' ? 'ready' : 'unknown';
  return {message, status, loading, phase,
   liveVoice: phase === 'translated' && message.trim().replace(/\s+/g, ' ') === 'Живые голоса' ? true : null};
 }

 function activate(overlay, action) {
  if (!overlay.host.isConnected || !overlay.control.isConnected) return null;
  const state = describe(overlay);
  if (action === 'start') {
   if (state.phase === 'processing' || state.phase === 'translated') return state;
   action = 'translate';
  }
  if (action === 'original') {
   if (state.phase !== 'translated') return state;
   action = 'translate';
  }
  if (!['status', 'translate', 'menu'].includes(action)) return null;
  if (action !== 'status') {
   const selector = action === 'translate' ? '.vot-translate-button' : '[aria-label="Меню"]';
   const button = overlay.root.querySelector(selector);
   if (!button) return null;
   button.dispatchEvent(new PointerEvent('pointerup', {
    button: 0, isPrimary: true, pointerType: 'mouse', bubbles: true, composed: true,
   }));
  }
  return describe(overlay);
 }

 // The observer clips a child video through its ancestor frames, including
 // out-of-process frames. A background document can defer the callback.
 function frameArea(video, localArea) {
  if (window === top || document.hidden || !localArea) return localArea;
  return new Promise(resolve => {
   const observer = new IntersectionObserver(([entry]) => {
    clearTimeout(timeout);
    observer.disconnect();
    resolve(Math.min(localArea, entry.intersectionRect.width * entry.intersectionRect.height));
   });
   const timeout = setTimeout(() => { observer.disconnect(); resolve(localArea); }, 150);
   observer.observe(video);
  });
 }

 async function run(command) {
  if (command.key) {
   const video = globalThis.__taigaMediaControls?.elements.get(command.key);
   const overlay = forVideo(video);
   return overlay ? activate(overlay, command.operation) : null;
  }
  if (command.operation !== 'probe') {
   const selection = globalThis[selectedOverlay];
   if (selection?.token !== command.token) return null;
   delete globalThis[selectedOverlay];
   const host = selection.host.deref();
   const overlay = host && readOverlay(host);
   if (!overlay || overlay.control !== selection.control.deref()) return null;
   const video = selection.video?.deref();
   if (selection.video && (!video || playerFor(overlay) !== video)) return null;
   return activate(overlay, command.operation);
  }
  let best = null;
  for (const overlay of overlaysInDocument()) {
   const video = playerFor(overlay);
   const area = video ? visibleArea(video) : 0;
   const priority = area > 0 ? (video.paused || video.ended ? 1 : 2) : 0;
   if (!best || priority > best.priority || (priority === best.priority && area > best.area)) {
    best = {overlay, video, area, priority};
   }
  }
  if (!best) return null;
  const area = await frameArea(best.video, best.area);
  if (command.token) globalThis[selectedOverlay] = {token: command.token,
   host: new WeakRef(best.overlay.host), control: new WeakRef(best.overlay.control),
   video: best.video ? new WeakRef(best.video) : null};
  return {...describe(best.overlay), area, priority: area > 0 ? best.priority : 0};
 }

 return {run, forVideo, describe};
})
