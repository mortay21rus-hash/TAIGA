(() => {
  if (location.origin !== 'https://chatgpt.com' || self !== top) return {status: 'wrongOrigin'};
  if (/^\/(auth|login)(\/|$)/.test(location.pathname)) return {status: 'login'};
  const visible = e => {
    const style = getComputedStyle(e);
    return e.getClientRects().length > 0 && style.display !== 'none' && style.visibility !== 'hidden';
  };
  const labels = new Set(['Начать голосовой разговор', 'Start voice conversation', 'Start voice chat', 'Use voice mode']);
  const buttons = [...document.querySelectorAll('form button[aria-label]')].filter(e =>
    labels.has((e.getAttribute('aria-label') || '').trim()) && !e.disabled && !e.hasAttribute('disabled') && visible(e));
  const signIn = /^(Войти|Log in|Sign in)$/iu;
  if (buttons.length === 0 && [...document.querySelectorAll('header button,header a')].some(e =>
    visible(e) && signIn.test((e.getAttribute('aria-label') || e.textContent).trim()))) return {status: 'login'};
  const editors = [...document.querySelectorAll('textarea,[contenteditable="true"],[role="textbox"]')].filter(visible);
  if (editors.some(e => (e.value || e.textContent || '').trim())) return {status: 'draft'};
  if (!editors.length || buttons.length !== 1) return {status: 'waiting'};
  buttons[0].click();
  return {status: 'clicked'};
})()
