((options = {}) => {
  const inspectFrames = options.inspectFrames === true;
  const limit = Number.isInteger(options.nodeLimit) && options.nodeLimit >= 0 && options.nodeLimit <= 10000 ? options.nodeLimit : 10000;
  const result = {
    url: location.href, x: scrollX, y: scrollY, ready: document.readyState,
    media: !!document.pictureInPictureElement, dormantMedia: false, forms: false, embedded: window.length !== 0,
    beforeUnload: typeof window.onbeforeunload === 'function', opaque: false, opaqueComponents: false, nodes: 0,
  };
  if (result.embedded && !inspectFrames) return result;
  const scope = options.root === undefined ? document : options.root;
  if (scope !== document && (!(scope instanceof ShadowRoot) || scope.ownerDocument !== document || !scope.host.isConnected)) {
    result.opaque = true;
    return result;
  }
  const roots = [scope];

  function awaitsFirstPlayback(element) {
    return element instanceof HTMLMediaElement && element.preload === 'none' &&
      element.paused && !element.autoplay && !element.seeking && !element.srcObject && !element.error &&
      element.readyState === HTMLMediaElement.HAVE_NOTHING &&
      element.networkState === HTMLMediaElement.NETWORK_IDLE &&
      element.currentTime === 0 && element.played.length === 0 &&
      navigator.mediaSession?.playbackState === 'none';
  }

  function changedSelection(select) {
    if (select.options.length > 1000) return true;
    // Let the browser apply implicit defaults and single/multiple selection
    // rules to fresh controls. The original form and options remain untouched.
    const form = document.createElement('form');
    const copy = document.createElement('select');
    copy.multiple = select.multiple;
    copy.size = select.size;
    for (const source of select.options) {
      const option = document.createElement('option');
      option.defaultSelected = source.defaultSelected;
      option.disabled = source.disabled || !!source.closest('optgroup')?.disabled;
      copy.append(option);
    }
    form.append(copy);
    HTMLFormElement.prototype.reset.call(form);
    return [...select.options].some((option, index) => option.selected !== copy.options[index].selected);
  }

  for (let index = 0; index < roots.length; index++) {
    const root = roots[index];
    const active = root.activeElement;
    // Sites often autofocus untouched search fields. Their values and native
    // edit markers are checked below; focus alone contains no draft to lose.
    if (active?.isContentEditable) {
      result.forms = true;
      return result;
    }
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
    let element;
    while ((element = walker.nextNode())) {
      if (++result.nodes > limit) { result.forms = true; return result; }
      if (element.shadowRoot) roots.push(element.shadowRoot);
      else if (element.localName.includes('-')) {
        if (!inspectFrames) { result.forms = true; return result; }
        // The native DOM can enumerate closed roots. Keep the live document
        // even if those roots are pristine, since components can own JS state.
        result.opaqueComponents = true;
      }
      if (element.matches('fencedframe,portal')) { result.embedded = true; result.opaque = true; return result; }
      if (element.matches('iframe,frame')) { result.embedded = true; if (!inspectFrames) return result; continue; }
      if (element.matches('video,audio,object,embed')) {
        if (!awaitsFirstPlayback(element)) { result.media = true; return result; }
        result.dormantMedia = true;
      }
      if (element.isContentEditable) { result.forms = true; return result; }
      if (element.matches('input,textarea,select')) {
        // Checkboxes and radios reflect their value attribute, defaulting to
        // "on" when it is absent. User edits affect checkedness instead.
        const checkable = element.type === 'checkbox' || element.type === 'radio';
        if (element.matches(':user-valid,:user-invalid') ||
            (!checkable && 'value' in element && 'defaultValue' in element && element.value !== element.defaultValue) ||
            ('checked' in element && element.checked !== element.defaultChecked) ||
            (checkable && element.indeterminate) ||
            (element.localName === 'select' && changedSelection(element))) {
          result.forms = true;
          return result;
        }
      }
    }
  }
  return result;
})
