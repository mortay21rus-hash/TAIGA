(config => {
  const pages = new Set(['history', 'settings', 'extensions', 'downloads', 'bookmarks', 'flags', 'version', 'credits', 'policy', 'inspect']);
  if (location.protocol !== 'chrome:' || !pages.has(location.hostname)) return false;
  const key = Symbol.for('taiga.internalAppearance');
  if (globalThis[key]) { globalThis[key].update(config); globalThis[key].refresh(); return true; }
  document.documentElement.dataset.taigaPage = location.hostname;
  const sheet = new CSSStyleSheet();
  const roots = new Map();
  let pending = 0;
  function update(value) {
    const scheme = value.theme === 'dark' ? 'dark' : value.theme === 'light' ? 'light' : 'light dark';
    sheet.replaceSync(`
      :root, :host {
        color-scheme: ${scheme} !important;
        --taiga-ink: light-dark(#172034,#f2f5fc);
        --taiga-secondary: light-dark(#506078,#bcc8da);
        --taiga-base: light-dark(#f0f3fb,#151922);
        --taiga-line: light-dark(#37496222,#eef7ff2b);
        --taiga-card: light-dark(#ffffffa8,#c9dfff14);
        --taiga-shine: light-dark(#fff,#e0f6ff2b);
        --taiga-solid: light-dark(#f9fbff,#252b36);
        --taiga-shadow: 0 8px 26px light-dark(#20385412,#0002), inset 0 1px 0 var(--taiga-shine);
        --taiga-accent: light-dark(#0365d5,#77bdff);
        --taiga-hover: light-dark(#597ea413,#adcaff17);
        --taiga-active: light-dark(#007aff22,#1581ff42);
        --taiga-field: light-dark(#fff9,#a6d7fd1c);
        --taiga-scene: radial-gradient(ellipse 75% 82% at 100% 0%,light-dark(#00bcdc25,#0ec4de32),transparent),
          radial-gradient(ellipse 80% 87% at 0% 100%,light-dark(#6068e422,#666ede33),transparent),
          linear-gradient(165deg,light-dark(#f1f3fa,#1b1e26),light-dark(#fafbff,#0e1116));
        --cr-primary-text-color: var(--taiga-ink) !important;
        --cr-secondary-text-color: var(--taiga-secondary) !important;
        --cr-primary-background-color: var(--taiga-solid) !important;
        --cr-card-background-color: var(--taiga-card) !important;
        --cr-card-border-radius: 20px !important;
        --cr-card-shadow: var(--taiga-shadow) !important;
        --cr-toolbar-background-color: transparent !important;
        --cr-toolbar-height: 72px;
        --cr-link-color: var(--taiga-accent) !important;
        --cr-focus-outline-color: var(--taiga-accent);
        --cr-checked-color: #087afd;
        --cr-button-border-color: var(--taiga-line);
        --cr-button-height: 32px;
        --cr-input-border-radius: 17px;
        --cr-input-background-color: var(--taiga-field);
        --cr-search-field-input-background: var(--taiga-field);
        --cr-search-field-input-border-radius: 22px;
        --cr-hover-background-color: var(--taiga-hover);
        --cr-icon-color: var(--taiga-secondary) !important;
        --cr-separator-color: var(--taiga-line);
        --cr-menu-background-color: var(--taiga-solid);
        --cr-dialog-background-color: var(--taiga-solid);
        --color-sys-on-surface: var(--taiga-ink) !important;
        --color-sys-on-surface-subtle: var(--taiga-secondary) !important;
        --color-sys-primary: var(--taiga-accent) !important;
        --color-sys-base-container: var(--taiga-solid);
        --color-sys-divider: var(--taiga-line);
        --color-sys-surface: var(--taiga-solid);
        --color-sys-state-hover-on-subtle: var(--taiga-hover);
        --color-sys-state-header-hover: var(--taiga-hover);
        --color-side-panel-content-background: transparent;
        font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif !important;
        font-size: 13px;
      }
      html { background:var(--taiga-base) !important; color:var(--taiga-ink) !important; }
      body {
        background:var(--taiga-scene) fixed !important;
        color:var(--taiga-ink) !important; margin:0;
        font-family:inherit !important; min-height:100vh;
      }
      input,button,select,textarea,cr-toolbar,h1,h2,h3 { font-family:inherit !important; }
      h1,h2,h3 { letter-spacing:-.018em; color:var(--taiga-ink) !important; }
      a { color:var(--taiga-accent); }
      :focus-visible { outline-color:var(--taiga-accent) !important; }
      :is(extensions-manager, settings-ui, history-app, bookmarks-app, downloads-manager, flags-app),
      :host(:is(extensions-manager, settings-ui, history-app, bookmarks-app, downloads-manager, flags-app)),
      :host(:is(extensions-manager,settings-ui)) #container, #main-container, #tabsContainer, #tabsScrollContainer,
      :host(extensions-item-list) #container, :host(extensions-item-list) #content-wrapper,
      :host(downloads-manager) #mainContainer, :host(history-app) #content,
      :is(extensions-toolbar, history-toolbar, downloads-toolbar, bookmarks-toolbar, cr-toolbar),
      :host(:is(extensions-toolbar, history-toolbar, downloads-toolbar, bookmarks-toolbar, cr-toolbar)) {
        background:transparent !important; color:var(--taiga-ink) !important;
      }
      #product-logo { border-radius:27%; width:32px !important; height:32px !important; }
      :host(cr-toolbar) h1 {
        font-size:23px !important; font-weight:700 !important; letter-spacing:-.035em;
        color:var(--taiga-ink) !important;
      }
      :host(cr-toolbar) #leftSpacer { gap:9px; }
      :host(cr-toolbar) #rightSpacer, .more-actions, #devModeLabel { color:var(--taiga-ink) !important; }
      :host(cr-toolbar) #search, cr-toolbar-search-field {
        border-radius:24px !important; box-shadow:inset 0 0 0 1px var(--taiga-line),var(--taiga-shadow) !important;
        background:var(--taiga-field) !important; color:var(--taiga-ink) !important;
      }
      :host(cr-toolbar-search-field) :is(#background,#stateBackground,#content,#searchTerm,#searchInput) {
        background:transparent !important; color:var(--taiga-ink) !important;
      }
      :host(cr-toolbar-search-field) #prompt, input::placeholder { color:var(--taiga-secondary) !important; }
      :host(extensions-toolbar) #devDrawer {
        background:transparent !important; box-shadow:none !important; border:0 !important;
      }
      :host(extensions-toolbar) #buttonStrip {
        padding-inline:20px; box-sizing:border-box; gap:9px;
        background:transparent !important; color:var(--taiga-ink) !important;
      }
      :host(extensions-manager) #left, :host(settings-ui) #left,
      :host(history-app) #contentSideBar, :host(bookmarks-app) #sidebar {
        background:var(--taiga-card) !important; box-shadow:var(--taiga-shadow) !important;
        box-sizing:border-box; border:1px solid var(--taiga-line) !important; border-radius:22px;
        margin:12px 0 18px 18px !important; height:calc(100% - 30px) !important;
        padding:10px 6px; overflow:auto;
      }
      :host(history-app) #contentSideBar { width:238px !important; flex:0 0 238px !important; }
      :host(settings-ui) #left:not([collapsed]) { flex:0 0 244px !important; min-width:244px; }
      :host(settings-ui) #left[collapsed] { flex:0 0 62px !important; }
      :host(settings-ui) #right { flex:0 1 32px !important; }
      :host(settings-ui) #main { flex:1 1 auto !important; min-width:0; }
      :host(settings-menu) .cr-nav-menu-item { padding-inline:12px !important; }
      :host(settings-menu) .menu-label { white-space:normal; overflow-wrap:anywhere; }
      :host(settings-subpage) { border-radius:20px; overflow:clip; }
      :host(:is(extensions-sidebar,settings-menu)), extensions-sidebar, settings-menu,
      :host(extensions-sidebar) #sectionMenu, :host(history-side-bar) #menu, :host(settings-menu) #menu {
        background:transparent !important; box-shadow:none !important;
        box-sizing:border-box; max-width:100%; width:100% !important;
      }
      .cr-nav-menu-item, .cr-vertical-tab {
        color:var(--taiga-ink) !important; border-radius:12px !important; box-sizing:border-box;
        margin:3px 4px !important; max-width:calc(100% - 8px) !important;
        font-weight:500; text-decoration:none !important;
      }
      .cr-nav-menu-item .menu-label, .cr-nav-menu-item span { color:inherit !important; }
      .cr-nav-menu-item:hover { background:var(--taiga-hover) !important; }
      .cr-nav-menu-item.selected, .cr-nav-menu-item[aria-current="page"],
      :host([selected]) .cr-nav-menu-item, .cr-vertical-tab.selected {
        background:var(--taiga-active) !important; color:var(--taiga-ink) !important;
        box-shadow:inset 0 0 0 1px #389afa55; font-weight:650;
      }
      #discover-more-text a { color:var(--taiga-accent) !important; text-decoration:none; }
      #scrollableShadow, .cr-scrollable-top-shadow { opacity:0 !important; }
      :host(extensions-item) #card, .cr-card, .card, :host(downloads-item) #content,
      :host(settings-section) #card, :host(settings-subpage) #card,
      :host(history-item) #item-container {
        border-radius:20px !important; border:1px solid var(--taiga-line) !important;
        background:var(--taiga-card) !important; box-shadow:var(--taiga-shadow) !important;
        color:var(--taiga-ink) !important; box-sizing:border-box;
      }
      :host(extensions-item) #card { transition:box-shadow .16s ease,background .16s ease; }
      :host(extensions-item) #card:hover {
        box-shadow:var(--taiga-shadow),0 0 0 1px var(--taiga-accent) !important;
      }
      :host(extensions-item) #name { color:var(--taiga-ink) !important; font-size:15px; font-weight:650; }
      .cr-secondary-text, #description, #version, #devInfo, .secondary, .secondary-text, .sublabel {
        color:var(--taiga-secondary) !important;
      }
      :host(extensions-item) #icon { border-radius:12px; }
      :host(extensions-item-list) .section-header { font-size:19px !important; font-weight:650; }
      :host(extensions-item) #button-strip { border-top:1px solid var(--taiga-line); }
      :host(settings-ui) #main { padding-inline:22px; box-sizing:border-box; }
      :host(settings-subpage) #header, .cr-row, .cr-link-row, .cr-title-text, .cr-radio-label,
      :host(settings-section), :host(cr-link-row) #label, :host(cr-link-row) #startIcon,
      :host(settings-toggle-button), settings-subpage, settings-section, .page-title {
        color:var(--taiga-ink) !important;
      }
      :host(settings-subpage) #header { background:transparent !important; }
      cr-button:not(.action-button):not([disabled]), :host(cr-button:not(.action-button):not([disabled])) {
        background:var(--taiga-field) !important; border-color:var(--taiga-line) !important;
        border-radius:16px !important; color:var(--taiga-ink) !important;
        box-shadow:inset 0 1px 0 var(--taiga-shine) !important;
      }
      cr-button:hover:not([disabled]) { background-color:var(--taiga-active) !important; }
      cr-icon-button { --cr-icon-button-fill-color:var(--taiga-secondary); }
      :host(cr-toggle) { --cr-toggle-checked-bar-color:#0a84ff; }
      :host(cr-dialog) dialog, :host(cr-action-menu) dialog, cr-drawer {
        background:var(--taiga-solid) !important; color:var(--taiga-ink) !important; border-radius:20px;
      }
      .centered-message, #no-downloads, #noResults, #message, #no-downloads > *,
      .experiment .permalink, .experiment .description, .experiment .platforms, .experiment-name,
      :host(flags-app) #body, :host(flags-app) #body p, :host(flags-app) #warning,
      :host(flags-app) .blurb-container, :host(flags-app) .body { color:var(--taiga-secondary) !important; }
      :host(flags-app) .blurb-warning { color:light-dark(#a32c13,#ff9f7d) !important; }
      :host(flags-experiment) .experiment-name { font-size:14px; color:var(--taiga-ink) !important; }
      .experiment .experiment-select {
        background-color:var(--taiga-solid); color:var(--taiga-ink); border-radius:8px;
      }
      :host(flags-app) #header { background:var(--taiga-solid) !important; box-shadow:var(--taiga-shadow); }
      :host(flags-experiment) .experiment, :host(flags-app) #search {
        background:var(--taiga-card) !important; color:var(--taiga-ink) !important;
        border:1px solid var(--taiga-line) !important; border-radius:16px; padding:16px; box-sizing:border-box;
      }
      :host(flags-experiment) :is(.body,.description,.platforms) { color:var(--taiga-secondary) !important; }
      :host(policy-app) .action-header-row {
        background:var(--taiga-solid) !important; color:var(--taiga-ink) !important;
        border-block:1px solid var(--taiga-line); box-shadow:var(--taiga-shadow);
      }
      :host(policy-app) #show-unset, :host(policy-table) .row { color:var(--taiga-ink) !important; }
      :host(policy-app) .warning-banner { background:var(--taiga-card) !important; }
      :root[data-taiga-page="credits"] body {
        box-sizing:border-box; max-width:1100px; margin:auto; padding:32px clamp(18px,4vw,48px);
      }
      :root[data-taiga-page="credits"] .page-title { font-size:26px; font-weight:700; }
      :root[data-taiga-page="credits"] :is(.product,.license) {
        color:var(--taiga-ink) !important; background:var(--taiga-card) !important;
        padding:13px 18px; border:1px solid var(--taiga-line); border-radius:14px; line-height:1.55;
      }
      :root[data-taiga-page="credits"] .show { color:var(--taiga-accent); }
      :root[data-taiga-page="credits"] pre { color:var(--taiga-ink); background:transparent; white-space:pre-wrap; }
      :root[data-taiga-page="inspect"] #container {
        padding:18px; gap:24px; box-sizing:border-box;
      }
      :root[data-taiga-page="inspect"] #navigation {
        width:210px; padding:20px 10px; box-sizing:border-box; background:var(--taiga-card);
        border:1px solid var(--taiga-line); border-radius:20px; box-shadow:var(--taiga-shadow);
      }
      #navigation #caption, #devices .content-header, #content > div > .content-header {
        font-size:21px; font-weight:650; color:var(--taiga-ink); padding:0 12px 16px;
        background:transparent; border:0;
      }
      #navigation .tab-header { padding:0; border:0; }
      #navigation .tab-header > button {
        display:block; width:100%; text-align:start; border-radius:12px; color:var(--taiga-ink);
        background:transparent; padding:10px 12px; margin:3px 0; font-weight:500;
      }
      #navigation .tab-header > button:hover { background:var(--taiga-hover); }
      #navigation .tab-header.selected > button { background:var(--taiga-active); color:var(--taiga-ink); }
      :root[data-taiga-page="inspect"] #content {
        min-width:0; border-radius:20px; background:var(--taiga-card); padding:20px; overflow:auto;
        border:1px solid var(--taiga-line); box-shadow:var(--taiga-shadow);
      }
      #device-settings .settings-bar { padding:6px 0; }
      #device-settings .settings-bar button {
        border-radius:16px; background:var(--taiga-field); color:var(--taiga-ink);
        border:1px solid var(--taiga-line); padding:6px 12px; cursor:pointer;
      }
      #device-settings .settings-bar button:disabled { opacity:.55; cursor:default; }
      :root[data-taiga-page="inspect"] .action { color:var(--taiga-accent); }
      :root[data-taiga-page="inspect"] #infobar { color:#222; }
      :root[data-taiga-page="version"] #outer {
        display:flex; flex-direction:column; box-sizing:border-box; gap:24px;
        padding:30px; width:min(1024px,100%); margin:0 auto;
      }
      #outer #logo {
        display:flex; align-items:center; gap:12px; width:100%; float:none;
        text-align:start; font-size:13px; color:var(--taiga-secondary);
      }
      #outer #logo img { width:46px; height:46px; border-radius:13px; }
      #outer #logo::before { content:"TAIGA"; order:1; font-size:22px; font-weight:700; color:var(--taiga-ink); }
      #outer #logo > :not(picture) { order:2; }
      #outer #inner {
        display:table; width:100%; max-width:none; border:1px solid var(--taiga-line);
        background:var(--taiga-card); border-radius:20px; box-shadow:var(--taiga-shadow);
        padding:12px; border-spacing:0; border-collapse:separate; line-height:1.55;
      }
      #inner .label { width:22%; min-width:115px; padding:9px; font-weight:600; }
      #inner .version, #inner .version-wide {
        padding:9px 14px; font-size:12px; color:var(--taiga-secondary) !important; overflow-wrap:anywhere;
      }
      #inner tr + tr td { border-top:1px solid var(--taiga-line); }
      @media (max-width:900px) { :host(cr-toolbar) h1 { font-size:18px !important; } }
      @media (prefers-reduced-motion:reduce) { :host(extensions-item) #card { transition:none; } }
      @media (prefers-reduced-transparency:reduce), (prefers-contrast:more) {
        :host,:root { --taiga-card:var(--taiga-solid); --taiga-scene:var(--taiga-base); --taiga-shadow:none; }
      }
    `);
  }
  // The legacy target chooser ships English-only markup. Restrict changes to
  // its static controls, leaving live targets, device names and warnings intact.
  function inspectLabels() {
    if (location.hostname !== 'inspect') return;
    const ru = config.language === 'ru';
    const title = ru ? 'Инструменты разработчика · TAIGA' : 'Developer Tools · TAIGA';
    if (document.title !== title) document.title = title;
    if (!ru) return;
    document.documentElement.lang = 'ru';
    const labels = {
      'Devices': 'Устройства', 'Pages': 'Страницы', 'Extensions': 'Расширения',
      'Apps': 'Приложения', 'Shared workers': 'Общие воркеры', 'Service workers': 'Сервис-воркеры',
      'Shared storage worklets': 'Модули общего хранилища', 'Remote debugging': 'Удалённая отладка',
      'Other': 'Другое', 'Discover USB devices': 'Искать USB-устройства',
      'Discover network targets': 'Искать устройства в сети', 'Port forwarding...': 'Проброс портов…',
      'Configure...': 'Настроить…', 'Open dedicated DevTools for Node': 'Открыть инструменты для Node',
    };
    for (const element of document.querySelectorAll(
      '#navigation .tab-header button, #content > div > .content-header, #device-settings label, #device-settings button'
    )) {
      for (const text of element.childNodes) {
        if (text.nodeType !== Node.TEXT_NODE) continue;
        const key = text.data.trim();
        if (Object.hasOwn(labels, key)) text.data = text.data.replace(key, labels[key]);
      }
    }
  }
  function enqueue() { if (!pending) pending = setTimeout(scan, 120); }
  function scan() {
    clearTimeout(pending);
    pending = 0;
    for (const [root, observer] of roots) {
      if (root !== document && !root.host.isConnected) { observer.disconnect(); roots.delete(root); }
    }
    inspectLabels();
    const queue = [document];
    let budget = 20000;
    while (queue.length && budget > 0) {
      const root = queue.shift();
      const logo = root.querySelector(location.hostname === 'version' ? '#logo picture img' : '#product-logo');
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
