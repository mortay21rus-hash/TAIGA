(() => {
  if (globalThis.__taigaPageTranslation?.version === 5) return true;
  const records = new Map(), byNode = new WeakMap();
  let sequence = 0, token = crypto.randomUUID?.() || String(Date.now()) + Math.random(), mode = false, dirty = true;
  let sentenceSegmenter, wordSegmenter;
  const hiddenParents = new Set();
  let visibilityPending = false, visibilityEvents;
  const protectedContent = 'vot-shadow-host,script,style,noscript,select,option,pre,code,svg,math,[contenteditable],[translate="no" i],.notranslate';
  const excluded = protectedContent + ',input,textarea';
  const hintFields = 'input[placeholder],textarea[placeholder]';
  const hintInputTypes = new Set(['text', 'search', 'email', 'tel', 'url']);
  const credentialHints = '[autocomplete~="one-time-code" i],[autocomplete~="current-password" i],[autocomplete~="new-password" i]';

  function keepsOriginal(element, selector = excluded) {
    for (; element; element = element.getRootNode().host) {
      if (element.closest(selector)) return true;
    }
    return false;
  }
  function translatableHint(field) {
    return field.matches(hintFields) && (field.localName === 'textarea' || hintInputTypes.has(field.type)) &&
      !field.matches(credentialHints) && !keepsOriginal(field, protectedContent);
  }
  function textContainer(node) {
    return node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
  }
  function readText(node) {
    return node.nodeType === Node.ELEMENT_NODE ? node.getAttribute('placeholder') : node.nodeValue;
  }
  function writeText(node, text) {
    // Only the site's hint is translated. The field's value and events stay under page control.
    if (node.nodeType === Node.ELEMENT_NODE) node.setAttribute('placeholder', text);
    else node.nodeValue = text;
  }
  function canTranslate(node, container) {
    return container && (container === node ? translatableHint(container) : !keepsOriginal(container));
  }
  function restoreEntry(entry) {
    if (entry.translated !== null && entry.node.isConnected && readText(entry.node) === entry.translated) {
      writeText(entry.node, entry.original);
    }
  }
  function* paragraphPieces(text) {
    const size = 1800;
    sentenceSegmenter ??= new Intl.Segmenter(undefined, {granularity: 'sentence'});
    const sentences = sentenceSegmenter.segment(text);
    let start = 0;
    while (text.length - start > size) {
      const limit = start + size;
      let end = sentences.containing(limit).index;
      if (end <= start) {
        wordSegmenter ??= new Intl.Segmenter(undefined, {granularity: 'word'});
        const word = wordSegmenter.segment(text.slice(start, limit + 64)).containing(size);
        end = word.index >= size / 2 ? start + word.index : limit;
        const preceding = text.charCodeAt(end - 1);
        if (preceding >= 0xD800 && preceding <= 0xDBFF) --end;
      }
      yield text.slice(start, end);
      start = end;
    }
    yield text.slice(start);
  }
  function recordTarget(id) {
    const [nodeID, part] = id.split('.');
    const entry = records.get(nodeID);
    return [entry, part === undefined ? entry : entry?.pieces?.[part]];
  }
  const settled = item => item.translated !== null || item.ignored || item.waiting;
  function markVisibilityChange() {
    if (mode && !dirty && hiddenParents.size) visibilityPending = true;
  }
  const visibilityObserver = new MutationObserver(markVisibilityChange);
  function clearVisibilityObservation() {
    visibilityObserver.disconnect();
    visibilityEvents?.abort();
    visibilityEvents = undefined;
    hiddenParents.clear();
    visibilityPending = false;
  }
  function observeHiddenText(parents) {
    if (!parents.size) return;
    const ancestors = new WeakSet(), roots = new Set([document]);
    const attributes = {attributeFilter: ['hidden', 'open', 'popover', 'class', 'style', 'aria-hidden']};
    for (const parent of parents) {
      hiddenParents.add(new WeakRef(parent));
      roots.add(parent.getRootNode());
      for (let ancestor = parent; ancestor && !ancestors.has(ancestor);
           ancestor = ancestor.assignedSlot ?? ancestor.parentElement ?? ancestor.getRootNode().host) {
        ancestors.add(ancestor);
        visibilityObserver.observe(ancestor, attributes);
      }
    }
    visibilityEvents = new AbortController();
    const options = {capture: true, passive: true, signal: visibilityEvents.signal};
    for (const root of roots) root.addEventListener('toggle', markVisibilityChange, options);
    for (const event of ['change', 'focusin', 'pointerover']) {
      document.addEventListener(event, markVisibilityChange, options);
    }
    window.addEventListener('resize', markVisibilityChange, options);
  }
  function checkRevealedText() {
    if (!visibilityPending || dirty) return;
    visibilityPending = false;
    // Check visibility once when the browser polls the translation state.
    // Animated style changes unrelated to hidden text never trigger a scan.
    for (const reference of hiddenParents) {
      const parent = reference.deref();
      if (!parent?.isConnected) hiddenParents.delete(reference);
      else if (parent.checkVisibility() && (!keepsOriginal(parent) || translatableHint(parent))) {
        dirty = true;
        break;
      }
    }
  }
  const observer = new MutationObserver(changes => {
    if (!mode || dirty) return;
    for (const change of changes) {
      const target = change.target;
      if (change.type === 'attributes') {
        const entry = byNode.get(target);
        if (change.attributeName === 'placeholder' && entry?.translated != null && readText(target) === entry.translated) continue;
        if (!translatableHint(target) && !records.has(entry?.id)) continue;
        dirty = true; break;
      }
      const element = target instanceof Element ? target : target.parentElement ?? target.getRootNode().host;
      if (keepsOriginal(element)) continue;
      if (change.type !== 'characterData') { dirty = true; break; }
      const entry = byNode.get(target);
      if (!entry || target.nodeValue !== entry.translated) { dirty = true; break; }
    }
  });
  const observation = {subtree: true, childList: true, characterData: true,
    attributeFilter: ['placeholder', 'type', 'autocomplete']};
  function* roots(root) {
    yield root;
    for (const element of root.querySelectorAll('*')) {
      if (element.shadowRoot && !element.closest(excluded)) yield* roots(element.shadowRoot);
    }
  }
  function* textTargets(root) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) yield node;
    yield* root.querySelectorAll(hintFields);
  }
  globalThis.__taigaPageTranslation = {
    version: 5,
    status() {
      checkRevealedText();
      return {token, mode, dirty, records: records.size};
    },
    scan() {
      mode = true; dirty = false;
      observer.disconnect(); observer.observe(document, observation);
      clearVisibilityObservation();
      for (const [id, entry] of records) {
        if (!entry.node.isConnected || entry.node.nodeType === Node.ELEMENT_NODE && !translatableHint(entry.node)) {
          restoreEntry(entry);
          records.delete(id);
          byNode.delete(entry.node);
        }
      }
      const hidden = new Set();
      const nodes = []; let characters = 0;
      function enqueue(id, text, language) {
        if (nodes.length >= 1000 || characters + text.length > 100000) { dirty = true; return; }
        nodes.push(language ? {id, text, language} : {id, text});
        characters += text.length;
      }
      const body = document.body || document.documentElement;
      for (const root of roots(body)) {
        // Document observers do not receive changes across a shadow boundary.
        if (root !== body) observer.observe(root, observation);
        for (const node of textTargets(root)) {
          const text = readText(node);
          let entry = byNode.get(node);
          if (entry && text !== (entry.translated ?? entry.original)) {
            records.delete(entry.id); byNode.delete(node); entry = undefined;
          }
          if (entry && (entry.pieces ? entry.pieces.every(settled) : settled(entry))) continue;
          if (!text || !text.trim() || !/\p{L}/u.test(text)) continue;
          const container = textContainer(node);
          if (!canTranslate(node, container)) continue;
          if (!container.checkVisibility()) { hidden.add(container); continue; }
          if (!entry) {
            entry = {id: String(++sequence), node, original: text, translated: null, ignored: false, waiting: false};
            if (text.length > 6000) {
              entry.pieces = Array.from(paragraphPieces(text), original => {
                const input = original.trim();
                return {original, input, translated: null, ignored: !/\p{L}/u.test(input), waiting: false};
              });
            }
            byNode.set(node, entry); records.set(entry.id, entry);
          }
          const labelled = container.closest('[lang]');
          const language = labelled === document.documentElement ? undefined : labelled?.lang;
          if (entry.pieces) {
            entry.pieces.forEach((piece, index) => {
              if (!settled(piece)) enqueue(entry.id + '.' + index, piece.input, language);
            });
          } else {
            enqueue(entry.id, entry.original, language);
          }
        }
      }
      observeHiddenText(hidden);
      return {token, nodes, language: document.documentElement.lang};
    },
    apply(expected, values, moreLanguages = false) {
      if (!mode || token !== expected) return {applied: 0};
      if (moreLanguages) dirty = true;
      let applied = 0;
      const changedParagraphs = new Set();
      for (const [id, text] of Object.entries(values)) {
        const [entry, item] = recordTarget(id);
        if (!item || !entry.node.isConnected || readText(entry.node) !== (entry.translated ?? entry.original) ||
            typeof text !== 'string' || !canTranslate(entry.node, textContainer(entry.node))) continue;
        if (item === entry) {
          entry.translated = text;
          writeText(entry.node, text);
        } else {
          // Keep the original separators when the provider trims a sentence.
          const result = text.trim();
          if (!result) { item.ignored = true; continue; }
          item.translated = result;
          changedParagraphs.add(entry);
        }
        ++applied;
      }
      for (const entry of changedParagraphs) {
        entry.translated = entry.pieces.map(piece => piece.translated === null
          ? piece.original : piece.original.replace(piece.input, () => piece.translated)).join('');
        writeText(entry.node, entry.translated);
      }
      return {applied};
    },
    settle(expected, ignored, waiting, moreLanguages = false) {
      if (!mode || token !== expected) return false;
      for (const id of ignored) { const [, item] = recordTarget(id); if (item) item.ignored = true; }
      for (const id of waiting) { const [, item] = recordTarget(id); if (item) item.waiting = true; }
      if (moreLanguages) dirty = true;
      return true;
    },
    retryWaiting() {
      for (const entry of records.values()) {
        for (const item of entry.pieces ?? [entry]) {
          if (item.waiting) { item.waiting = false; dirty = true; }
        }
      }
      return true;
    },
    restore() {
      observer.disconnect(); mode = false;
      clearVisibilityObservation();
      for (const entry of records.values()) {
        restoreEntry(entry);
        byNode.delete(entry.node);
      }
      records.clear(); token = crypto.randomUUID?.() || String(Date.now()) + Math.random(); dirty = false;
      return true;
    }
  };
  return true;
})()
