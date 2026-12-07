(() => {
  const host = location.hostname.toLowerCase();
  const rules = host === "chatgpt.com" || host === "www.chatgpt.com" ? {
    editor: '#prompt-textarea, [contenteditable].ProseMirror[role="textbox"]',
    send: 'button[data-testid="send-button"],button[aria-label="Send prompt"],button[aria-label="Send message"],button[aria-label="Отправить сообщение"],form button[aria-label="Отправить"],form button[aria-label="Send"]'
  } : host === "web.telegram.org" ? {
    editor: '#editable-message-text,.input-message-input,[contenteditable][data-placeholder]',
    scope: '.Composer,.input-message-container',
    send: 'button.send.main-button,button.btn-send,.btn-send button,button[aria-label="Send message"],button[aria-label="Отправить сообщение"]'
  } : host === "web.max.ru" || host === "max.ru" ? {
    editor: '[contenteditable][role="textbox"],textarea[placeholder]',
    scope: '.composerContainer',
    send: 'button[aria-label^="Отправить"],button[title^="Отправить"],button[data-testid="send-button"],button[aria-label="Отправить сообщение"],button[aria-label="Отправить"],button[title="Отправить"],button[aria-label="Send message"]'
  } : ["vk.ru", "vk.com", "m.vk.com", "www.avito.ru", "avito.ru"].includes(host) ? {
    editor: 'textarea[placeholder],[contenteditable][role="textbox"]',
    send: 'button[aria-label="Отправить"],button[aria-label="Отправить сообщение"],button[title="Отправить"],button[data-testid="send-button"],button[data-marker="messenger-compose-bar/send"],button[data-marker="send-button"],button.im-send-btn'
  } : null;
  window.__taigaMiniAppKeyboard?.dispose();
  if (!rules) return {installed: false};
  let composing = false;
  const start = () => { composing = true; };
  const end = () => { composing = false; };
  const keydown = event => {
    if (!event.isTrusted || event.defaultPrevented || event.key !== "Enter" ||
        event.shiftKey || event.ctrlKey || event.altKey || event.metaKey ||
        event.isComposing || composing || event.keyCode === 229) return;
    const element = event.composedPath().find(node => node instanceof Element);
    const editor = element?.closest(rules.editor);
    if (!editor || (!editor.isContentEditable && editor.tagName !== "TEXTAREA") ||
        editor.disabled || editor.readOnly || !(editor.value ?? editor.textContent ?? "").replace(/[\u200B-\u200D\uFEFF]/g, "").trim()) return;
    if (editor.tagName === "TEXTAREA" && !editor.matches('#prompt-textarea,.input-message-input') &&
        !/сообщен|message/.test((editor.getAttribute("placeholder") ?? "").toLowerCase())) return;
    const scope = (rules.scope ? editor.closest(rules.scope) : null) ?? editor.closest("form") ?? document;
    const button = [...scope.querySelectorAll(rules.send)].find(node =>
      !node.disabled && node.getAttribute("aria-disabled") !== "true" &&
      node.getClientRects().length && getComputedStyle(node).visibility !== "hidden");
    if (!button) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (!event.repeat) {
      // Telegram A's desktop Button handles mousedown instead of click. Use
      // the ordinary sequence: its touch/slow-click branch still fires once.
      if (host === "web.telegram.org" && button.matches('button.send.main-button')) {
        const r = button.getBoundingClientRect();
        for (const type of ["mousedown", "mouseup"]) button.dispatchEvent(new MouseEvent(type, {
          bubbles: true, cancelable: true, view: window, button: 0,
          buttons: type === "mousedown" ? 1 : 0, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2
        }));
      }
      button.click();
    }
  };
  document.addEventListener("compositionstart", start, true);
  document.addEventListener("compositionend", end, true);
  document.addEventListener("keydown", keydown, true);
  window.__taigaMiniAppKeyboard = {version: 4, inspect() {
    const editor = document.activeElement?.closest(rules.editor);
    return {version: 4, editorMatched: !!editor && editor.isContentEditable,
      textPresent: !!editor && !!(editor.value ?? editor.textContent ?? "").replace(/[\u200B-\u200D\uFEFF]/g, "").trim()};
  }, dispose() {
    document.removeEventListener("compositionstart", start, true);
    document.removeEventListener("compositionend", end, true);
    document.removeEventListener("keydown", keydown, true);
  }};
  return {installed: true};
})();
