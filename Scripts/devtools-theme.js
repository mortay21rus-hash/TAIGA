// DevTools modules are also imported by workers. Only style the inspector UI.
if (typeof document !== 'undefined' && location.protocol === 'devtools:') {
  const page = document.documentElement;
  page.lang = '__TAIGA_LOCALE__';
  const base = new CSSStyleSheet();
  base.replaceSync(`
    html {
      --taiga-ink: #1b2537;
      --taiga-muted: #526074;
      --taiga-surface: #f9fbff;
      --taiga-base: #edf2fb;
      --taiga-line: #5c719025;
      --taiga-glass: linear-gradient(110deg, #f8faff, #e1eefc 55%, #cbecef);
      --taiga-accent: #0567d2;
      --taiga-wash: #036ce51c;
    }
    html.theme-with-dark-background {
      --taiga-ink: #edf3fa;
      --taiga-muted: #b7c3d6;
      --taiga-surface: #1c202a;
      --taiga-base: #151923;
      --taiga-line: #cfe7ff26;
      --taiga-glass: linear-gradient(110deg, #282e45, #1b2532 50%, #1f3a47);
      --taiga-accent: #69b8ff;
      --taiga-wash: #419aff33;
    }
    html:root {
      --sys-color-base: var(--taiga-base) !important;
      --sys-color-cdt-base-container: var(--taiga-base) !important;
      --sys-color-surface: var(--taiga-surface) !important;
      --sys-color-surface1: var(--taiga-base) !important;
      --sys-color-surface2: var(--taiga-base) !important;
      --sys-color-surface3: var(--taiga-wash) !important;
      --sys-color-divider: var(--taiga-line) !important;
      --sys-color-on-surface: var(--taiga-ink) !important;
      --sys-color-on-surface-subtle: var(--taiga-muted) !important;
      --sys-color-primary: var(--taiga-accent) !important;
      --sys-color-state-hover-on-subtle: var(--taiga-wash) !important;
      --default-font-family: -apple-system, system-ui, sans-serif !important;
      --monospace-font-family: 'SF Mono', Menlo, monospace !important;
    }
    #-blink-dev-tools { background:var(--taiga-glass); }
  `);
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, base];
  const bars = new CSSStyleSheet();
  bars.replaceSync(`
    .tabbed-pane-header {
      background:var(--taiga-glass) !important;
      border-bottom:1px solid var(--taiga-line) !important;
      padding-inline:4px;
    }
    .tabbed-pane-header-tab {
      border-radius:12px !important;
      font-weight:500;
      padding-inline:10px !important;
      margin-block:2px;
      height:calc(100% - 4px) !important;
    }
    .tabbed-pane-header-tab.selected {
      color:var(--taiga-accent) !important;
      background:var(--taiga-wash) !important;
      box-shadow:inset 0 0 0 1px var(--taiga-line);
    }
    .tabbed-pane-header-tab:hover { background:var(--taiga-wash) !important; }
    .tabbed-pane-tab-slider { opacity:0; }
  `);
  // Tabbed panes own their own shadow sheets. Leave editors, DOM trees and
  // inspected-page content alone, including all event handlers and shortcuts.
  function stylePanes(root, depth = 0) {
    if (depth > 8) return;
    if (root.querySelector('.tabbed-pane-header') && !root.adoptedStyleSheets.includes(bars)) {
      root.adoptedStyleSheets = [...root.adoptedStyleSheets, bars];
    }
    for (const host of root.querySelectorAll('.tabbed-pane, .split-widget, .widget, .inspector-view')) {
      if (host.shadowRoot) stylePanes(host.shadowRoot, depth + 1);
    }
  }
  for (const delay of [100, 550, 1700, 3500]) setTimeout(() => stylePanes(document), delay);
}
