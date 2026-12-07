(config => {
  const pages = new Set(['history', 'settings', 'extensions', 'downloads', 'bookmarks', 'flags', 'version', 'credits', 'policy', 'inspect']);
  if (location.protocol !== 'chrome:' || !pages.has(location.hostname)) return false;
  const key = Symbol.for('taiga.internalAppearance');
  if (globalThis[key]) { globalThis[key].update(config); globalThis[key].refresh(); return true; }
  const sheet = new CSSStyleSheet();
  const roots = new Map();
  let pending = 0;
  function update(value) {
    const scheme = value.theme === 'dark' ? 'dark' : value.theme === 'light' ? 'light' : 'light dark';
    sheet.replaceSync(`
      :root, :host {
        color-scheme: ${scheme};
        --taiga-background: light-dark(#f5f5f7, #202024);
        --taiga-card: light-dark(#ffffff, #2b2b30);
        --taiga-line: light-dark(#00000012, #ffffff18);
        --cr-primary-text-color: light-dark(#1d1d1f, #f5f5f7);
        --cr-secondary-text-color: light-dark(#6e6e73, #ababaf);
        --cr-card-background-color: var(--taiga-card);
        --cr-card-border-radius: 12px;
        --cr-card-shadow: 0 1px 3px light-dark(#0000000a, #00000030);
        --cr-toolbar-background-color: var(--taiga-background);
        --cr-toolbar-height: 60px;
        --cr-link-color: AccentColor;
        --cr-focus-outline-color: AccentColor;
        --cr-checked-color: AccentColor;
        --cr-button-border-color: var(--taiga-line);
        --cr-button-height: 30px;
        --cr-input-border-radius: 8px;
        --cr-input-background-color: light-dark(#e9e9ed, #36363c);
        --cr-search-field-input-background: light-dark(#e9e9ed, #36363c);
        --cr-search-field-input-border-radius: 9px;
        font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif !important;
        font-size: 13px;
      }
      html, body { background: var(--taiga-background) !important; color: var(--cr-primary-text-color); font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif !important; }
      input, button, select, textarea { font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif !important; }
      body { margin: 0; }
      cr-toolbar, cr-drawer { font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif !important; }
      h1, h2 { letter-spacing: -.015em; }
      cr-button { border-radius: 8px !important; }
      #product-logo { border-radius: 22%; }
      .card, .cr-card { border-radius: 12px !important; border: 1px solid var(--taiga-line); box-shadow: 0 1px 3px #00000008; }
      cr-side-nav-item, .cr-nav-menu-item { border-radius: 8px; }
      a { color: AccentColor; }
      :focus-visible { outline-color: AccentColor; }
    `);
  }
  function enqueue() { if (!pending) pending = setTimeout(scan, 120); }
  function scan() {
    clearTimeout(pending);
    pending = 0;
    for (const [root, observer] of roots) {
      if (root !== document && !root.host.isConnected) { observer.disconnect(); roots.delete(root); }
    }
    const queue = [document];
    let budget = 20000;
    while (queue.length && budget > 0) {
      const root = queue.shift();
      const logo = root.querySelector('#product-logo');
      if (logo && config.logo?.startsWith('data:image/png;base64,') && logo.dataset.taigaBrand !== 'true') {
        logo.srcset = config.logo; logo.src = config.logo; logo.alt = 'TAIGA'; logo.dataset.taigaBrand = 'true';
        for (const source of logo.closest('picture')?.querySelectorAll('source') ?? []) source.srcset = config.logo;
      }
      if (!roots.has(root) && roots.size < 512) {
        if (!root.adoptedStyleSheets.includes(sheet)) root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];
        const observer = new MutationObserver(enqueue);
        observer.observe(root, {childList: true, subtree: true});
        roots.set(root, observer);
      }
      for (const element of root.querySelectorAll('*')) {
        if (--budget < 0) break;
        if (element.shadowRoot) queue.push(element.shadowRoot);
      }
    }
  }
  update(config);
  scan();
  // WebUI modules may upgrade an existing element after its initial load.
  const timers = [150, 500, 1500, 3500].map(delay => setTimeout(scan, delay));
  addEventListener('pagehide', () => {
    clearTimeout(pending); timers.forEach(clearTimeout);
    for (const observer of roots.values()) observer.disconnect();
    roots.clear();
  }, {once: true});
  Object.defineProperty(globalThis, key, {value: {update, refresh: scan}});
  return true;
})
