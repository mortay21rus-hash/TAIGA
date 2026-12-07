((token, allowCollapsed = true) => {
  const sensitive = element => {
    if (!element || element.closest('[inert],[data-taiga-sensitive="true"]')) return true;
    const type = (element.getAttribute('type') ?? '').toLowerCase();
    const autocomplete = (element.getAttribute('autocomplete') ?? '').toLowerCase().split(/\s+/);
    return type === 'password' || autocomplete.some(value => /^(?:.*password|one-time-code|cc-.*)$/.test(value)) ||
      /password|passcode|парол|otp|verification|security.?code|cvv|cvc|card.?number/i.test(
        [element.id, element.getAttribute('name'), element.getAttribute('aria-label')].filter(Boolean).join(' '));
  };
  let element = document.activeElement;
  while (element?.shadowRoot?.activeElement) element = element.shadowRoot.activeElement;
  if (element?.matches('iframe,frame')) return null;
  if (element?.matches('input,textarea') && sensitive(element)) return null;
  const input = element instanceof HTMLTextAreaElement ||
    element instanceof HTMLInputElement && ['text','search','url','tel'].includes(element.type);
  const selection = getSelection();
  let range = selection?.rangeCount ? selection.getRangeAt(0).cloneRange() : null;
  const rich = element?.isContentEditable === true;
  const editable = (input || rich) && !sensitive(element) && !element.disabled && !element.readOnly;
  let start = input ? element.selectionStart : null, end = input ? element.selectionEnd : null;
  if (editable && input && (start == null || start === end)) {
    if (!allowCollapsed) return null;
    start = 0; end = element.value.length;
  }
  if (editable && rich && (!range || range.collapsed || !element.contains(range.commonAncestorContainer))) {
    if (!allowCollapsed) return null;
    range = document.createRange(); range.selectNodeContents(element);
  }
  if (!editable && (!range || range.collapsed)) return null;
  const anchor = editable ? element : range.commonAncestorContainer.parentElement;
  if (!anchor || sensitive(anchor) || anchor.closest('input[type="password"]')) return null;
  const original = editable ? (input ? element.value : element.innerHTML) : range.toString();
  const text = editable && input ? element.value.slice(start,end) : range.toString();
  if (!text.trim() || text.length > 30000) return null;
  const current = () => anchor.isConnected && (editable ?
    !element.disabled && !element.readOnly && !sensitive(element) && (input ? element.value : element.innerHTML) === original :
    range.commonAncestorContainer.isConnected && range.toString() === original);
  const rect = () => {
    const r = editable && input ? element.getBoundingClientRect() : range.getBoundingClientRect();
    return {x:r.x,y:r.y,width:r.width,height:r.height};
  };
  const snapshot = () => current() ? {token,text,editable,focused:document.hasFocus(),rect:rect()} : null;
  globalThis.__taigaTextEditor = {
    token, snapshot, rect,
    prepare(expected) {
      if (expected !== token || !editable || !current()) return false;
      element.focus({preventScroll:true});
      if (input) element.setSelectionRange(start,end);
      else { selection.removeAllRanges(); selection.addRange(range); }
      return current();
    },
    dispose(expected) { if (expected === token) delete globalThis.__taigaTextEditor; }
  };
  return snapshot();
})
