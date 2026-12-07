(() => {
 if (location.origin !== 'https://chatgpt.com' || self !== top) return {active:false};
 // An enabled request URL alone is insufficient. This control explicitly exits
 // the actual mode currently rendered by ChatGPT (Russian/English UI).
 const labels = new Set([
  'Выйти из режима временного чата', 'Выйти из временного чата',
  'Exit temporary chat', 'Exit Temporary Chat', 'Turn off temporary chat'
 ]);
 const visible = e => e.getClientRects().length > 0 && getComputedStyle(e).visibility !== 'hidden';
 const buttons = [...document.querySelectorAll('button[aria-label]')].filter(visible);
 const exit = buttons.some(e => labels.has((e.getAttribute('aria-label') ?? '').trim()));
 // Once the conversation begins, ChatGPT replaces Exit with Save chat. The
 // temporary request plus that actual conversion control proves the mode.
 const saveLabels = new Set(['Сохранить чат', 'Save chat', 'Save Chat']);
 const active = exit || new URL(location.href).searchParams.get('temporary-chat') === 'true' &&
  buttons.some(e => saveLabels.has((e.getAttribute('aria-label') ?? '').trim()));
 return {active};
})()
