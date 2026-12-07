async function probeYouTubeIsolation(videoID) {
  const player = document.querySelector('#movie_player');
  const response = player?.getPlayerResponse?.();
  const track = player?.getAudioTrack?.();
  const media = {
    videoId: response?.videoDetails?.videoId === videoID,
    duration: Number(response?.videoDetails?.lengthSeconds) > 0,
    volume: Number.isFinite(player?.getVolume?.()),
    privateGM: typeof GM !== 'undefined' && typeof GM.getValue === 'function',
    nativeDuration: typeof player?.getDuration === 'function' && Number.isFinite(player.getDuration()) && player.getDuration() > 0,
    trackLanguageInfo: typeof track?.getLanguageInfo === 'function' && typeof track.getLanguageInfo()?.id === 'string',
  };
  const config = globalThis.ytcfg?.data_ ?? {};
  const candidate = config.PLAYER_JS_URL ?? config.JS_URL ?? [...document.scripts].map(script => script.src).find(src => src.includes('/s/player/') && src.includes('/base.js'));
  if (typeof candidate !== 'string') return { media, solver: { ok: false, reason: 'public-player-js-unavailable' } };
  const playerURL = new URL(candidate, location.origin);
  const parts = playerURL.pathname.split('/');
  if (playerURL.origin !== 'https://www.youtube.com' || parts[1] !== 's' || parts[2] !== 'player' || !/^[A-Za-z0-9_-]+$/.test(parts[3] ?? '') || parts.at(-1) !== 'base.js') return { media, solver: { ok: false, reason: 'unexpected-player-js-address' } };
  const downloaded = await fetch(playerURL, { credentials: 'omit', signal: AbortSignal.timeout(10000) });
  if (!downloaded.ok) return { media, solver: { ok: false, reason: 'public-player-js-download-failed' } };
  const code = await downloaded.text();
  if (code.length > 8 * 1024 * 1024) return { media, solver: { ok: false, reason: 'player-js-too-large' } };
  const result = await new Promise(resolve => {
    const frame = document.createElement('iframe');
    const channel = new MessageChannel();
    const id = crypto.randomUUID(), input = 'abcdefghijklmnopqrstuvwxyz';
    frame.style.display = 'none'; frame.setAttribute('sandbox', 'allow-scripts');
    const finish = value => { clearTimeout(timer); channel.port1.close(); channel.port2.close(); frame.remove(); resolve(value); };
    const timer = setTimeout(() => finish({ ok: false, reason: 'sandbox-timeout' }), 15000);
    channel.port1.onmessage = event => {
      const reply = event.data;
      if (reply?.id !== id) return;
      const output = reply.result?.n;
      finish({ ok: reply.ok === true && reply.apiFree === true && typeof output === 'string' && output !== input && !output.startsWith('enhanced_except_') && /^[A-Za-z0-9_-]{4,4096}$/.test(output), apiFree: reply.apiFree === true, expressionBytes: code.length, syntheticInput: true });
    };
    frame.addEventListener('load', () => frame.contentWindow?.postMessage({ type: 'TAIGA_YOUTUBE_CHALLENGE', id, code, n: input }, '*', [channel.port2]), { once: true });
    frame.addEventListener('error', () => finish({ ok: false, reason: 'sandbox-load-failed' }), { once: true });
    frame.src = chrome.runtime.getURL('/youtube-solver.html');
    (document.body ?? document.documentElement).append(frame);
  });
  return { media, solver: result };
}
