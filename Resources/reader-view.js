(config => {
  const key = Symbol.for('taiga.reader');
  if (config.updateOnly) {
    const current = globalThis[key];
    if (current?.dialog.isConnected) { current.apply(config); return {active: true}; }
    return {active: false};
  }
  if (globalThis[key]?.dialog.isConnected) { globalThis[key].close(); return {active: false}; }
  if (!['http:', 'https:', 'file:'].includes(location.protocol)) throw new Error('На этой странице режим чтения недоступен');
  if (document.getElementsByTagName('*').length > 30000) throw new Error('Эта страница слишком большая для режима чтения');
  const article = new Readability(document.cloneNode(true), {maxElemsToParse: 30000, charThreshold: 200, serializer: node => node}).parse();
  if (!article || article.length < 150) throw new Error('На странице не найден текст статьи для чтения');
  const allowed = new Set('p div section article main h1 h2 h3 h4 h5 h6 span a strong b em i u s small sup sub mark blockquote pre code ul ol li dl dt dd figure figcaption img picture source video audio table thead tbody tfoot tr th td caption br hr'.split(' '));
  const drop = new Set('script style iframe object embed svg math input textarea select button form template'.split(' '));
  let remaining = 30000;
  function url(value, media = false) {
    try {
      const parsed = new URL(value, document.baseURI);
      return (media ? ['https:', 'http:'] : ['https:', 'http:', 'mailto:', 'tel:']).includes(parsed.protocol) ? parsed.href : null;
    } catch { return null; }
  }
  function copy(node, depth = 0) {
    if (--remaining < 0 || depth > 64) return document.createTextNode('');
    if (node.nodeType === Node.TEXT_NODE) return document.createTextNode(node.textContent);
    if (node.nodeType !== Node.ELEMENT_NODE || drop.has(node.localName)) return document.createTextNode('');
    const target = document.createElement(allowed.has(node.localName) ? node.localName : 'div');
    if (node.id) target.id = 'taiga-reader-' + node.id;
    if (node.localName === 'a') {
      const href = node.getAttribute('href');
      if (href?.startsWith('#')) target.setAttribute('href', '#taiga-reader-' + href.slice(1));
      else if (href && url(href)) target.setAttribute('href', url(href));
      target.rel = 'noreferrer noopener';
    }
    if (['img', 'source', 'video', 'audio'].includes(node.localName)) {
      const source = node.getAttribute('src') || node.getAttribute('data-src');
      if (source && url(source, true)) target.setAttribute('src', url(source, true));
      if (node.localName === 'img') { target.alt = node.getAttribute('alt') || ''; target.loading = 'lazy'; }
      if (node.localName === 'video' || node.localName === 'audio') { target.controls = true; target.preload = 'none'; }
    }
    if (['th', 'td'].includes(node.localName)) {
      for (const attribute of ['colspan', 'rowspan']) {
        const value = Number(node.getAttribute(attribute));
        if (Number.isInteger(value) && value > 0 && value <= 100) target.setAttribute(attribute, String(value));
      }
    }
    for (const child of node.childNodes) target.append(copy(child, depth + 1));
    return target;
  }
  const dialog = document.createElement('dialog');
  dialog.dataset.taigaReader = '';
  dialog.setAttribute('aria-label', 'Режим чтения TAIGA');
  const host = document.createElement('div');
  dialog.append(host);
  const shadow = host.attachShadow({mode: 'closed'});
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(`
    :host { color-scheme: ${config.theme === 'dark' ? 'dark' : config.theme === 'light' ? 'light' : 'light dark'}; --paper: light-dark(#faf9f6, #252528); --ink: light-dark(#252528, #eeeeed); font: 18px/1.7 -apple-system, BlinkMacSystemFont, system-ui, sans-serif; color: var(--ink); }
    * { box-sizing: border-box; }
    header { position: sticky; top: 0; display: flex; align-items: center; justify-content: space-between; gap: 12px; padding: 12px 24px; border-bottom: 1px solid light-dark(#0001,#fff2); background: var(--paper); z-index: 1; font-size: 13px; }
    nav { display: flex; gap: 8px; align-items: center; }
    button { border: 1px solid light-dark(#0002,#fff3); border-radius: 8px; background: light-dark(#fff,#36363b); color: inherit; padding: 5px 12px; font: inherit; cursor: pointer; }
    button:focus-visible { outline: 2px solid AccentColor; }
    main { max-width: var(--reader-width,800px); font-size: var(--reader-size,18px); font-family: var(--reader-font,-apple-system, BlinkMacSystemFont, system-ui, sans-serif); line-height: var(--reader-line,1.7); margin: 0 auto; padding: 40px 36px 100px; overflow-wrap: anywhere; }
    h1 { font-size: 2em; line-height: 1.2; letter-spacing: -.025em; }
    h2,h3,h4 { line-height: 1.3; }
    p { margin: 1.1em 0; }
    .metadata { color: light-dark(#6e6e73,#aaaab0); font-size: .78em; }
    a { color: light-dark(#0069c9,#8bc2ff); }
    img,video { display: block; max-width: 100%; height: auto; margin: 1.5em auto; border-radius: 6px; }
    audio { max-width: 100%; }
    pre { overflow: auto; background: light-dark(#00000008,#ffffff0c); padding: 16px; border-radius: 8px; }
    code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: .85em; }
    blockquote { border-left: 3px solid light-dark(#0002,#fff3); margin-left: 0; padding-left: 20px; }
    table { border-collapse: collapse; display: block; overflow: auto; }
    td,th { border: 1px solid light-dark(#0002,#fff3); padding: 8px 12px; }
    figcaption { color: light-dark(#6e6e73,#aaaab0); font-size: .8em; text-align: center; }
  `);
  shadow.adoptedStyleSheets = [sheet];
  const outer = new CSSStyleSheet();
  outer.replaceSync('dialog[data-taiga-reader] { position: fixed !important; inset: 0 !important; margin: 0 !important; padding: 0 !important; width: 100vw !important; max-width: none !important; height: 100vh !important; max-height: none !important; border: 0 !important; overflow: auto !important; background: light-dark(#faf9f6,#252528) !important; color-scheme: ' + (config.theme === 'dark' ? 'dark' : config.theme === 'light' ? 'light' : 'light dark') + ' !important; }');
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, outer];
  const previousFocus = document.activeElement;
  const close = () => {
    dialog.close(); dialog.remove();
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter(item => item !== outer);
    if (previousFocus?.isConnected) previousFocus.focus({preventScroll: true});
    delete globalThis[key];
  };
  const header = document.createElement('header');
  const label = document.createElement('span'); label.textContent = article.siteName || location.hostname || 'TAIGA'; header.append(label);
  const controls = document.createElement('nav');
  const main = document.createElement('main');
  let font = 18;
  function apply(options) {
    const value = options.reader || {};
    const papers = {
      light: ['#faf9f6', '#252528', 'light'],
      sepia: ['#f3ead7', '#393023', 'light'],
      dark: ['#252528', '#eeeeed', 'dark'],
      automatic: ['light-dark(#faf9f6,#252528)', 'light-dark(#252528,#eeeeed)', options.theme === 'dark' ? 'dark' : options.theme === 'light' ? 'light' : 'light dark']
    };
    const paper = papers[value.paper] || papers.automatic;
    font = Number.isInteger(value.fontSize) && value.fontSize >= 14 && value.fontSize <= 32 ? value.fontSize : 18;
    host.style.setProperty('--paper', paper[0]); host.style.setProperty('--ink', paper[1]);
    host.style.colorScheme = paper[2]; dialog.style.setProperty('color-scheme', paper[2], 'important');
    dialog.style.setProperty('background', paper[0], 'important');
    host.style.setProperty('--reader-size', font + 'px');
    host.style.setProperty('--reader-width', ([600,800,1000].includes(value.width) ? value.width : 800) + 'px');
    host.style.setProperty('--reader-font', value.typeface === 'serif' ? 'ui-serif, "New York", "Iowan Old Style", Palatino, serif' : '-apple-system, BlinkMacSystemFont, system-ui, sans-serif');
    host.style.setProperty('--reader-line', String(Number.isFinite(value.lineHeight) && value.lineHeight >= 1.3 && value.lineHeight <= 2.2 ? value.lineHeight : 1.7));
    main.style.fontSize = '';
  }
  function button(text, title, action) { const item = document.createElement('button'); item.textContent = text; item.title = title; item.setAttribute('aria-label', title); item.addEventListener('click', action); controls.append(item); }
  button('A-', 'Уменьшить текст', () => { font = Math.max(14, font - 2); main.style.fontSize = font + 'px'; });
  button('A+', 'Увеличить текст', () => { font = Math.min(32, font + 2); main.style.fontSize = font + 'px'; });
  button('Готово', 'Вернуться к странице', close);
  header.append(controls);
  const title = document.createElement('h1'); title.textContent = article.title;
  const published = article.publishedTime ? new Date(article.publishedTime) : null;
  const byline = document.createElement('div'); byline.className = 'metadata'; byline.textContent = [article.byline, published && Number.isFinite(published.getTime()) ? published.toLocaleDateString('ru-RU') : null].filter(Boolean).join(' · ');
  main.append(title, byline, copy(article.content));
  shadow.append(header, main);
  apply(config);
  dialog.addEventListener('cancel', event => { event.preventDefault(); close(); });
  document.documentElement.append(dialog);
  dialog.showModal();
  Object.defineProperty(globalThis, key, {value: {dialog, close, apply}, configurable: true});
  return {active: true, title: article.title};
})
