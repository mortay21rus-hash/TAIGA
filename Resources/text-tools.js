((config, captureText) => {
  if(!['http:','https:'].includes(location.protocol))return;
  if (globalThis.__taigaTextTools?.nonce === config.nonce) { globalThis.__taigaTextTools.configure(config); return; }
  globalThis.__taigaTextTools?.dispose();
  const host = document.createElement('taiga-text-tools');
  // A closed shadow tree keeps page styles, handlers and generated content out
  // of the tools. Native actions are restricted to trusted events in this world.
  const shadow = host.attachShadow({mode:'closed'});
  const css = new CSSStyleSheet();
  css.replaceSync(`
    :host{all:initial;position:fixed!important;inset:0!important;pointer-events:none!important;z-index:2147483647!important;color-scheme:light dark!important}
    *{box-sizing:border-box} [hidden]{display:none!important}
    .surface{position:fixed;pointer-events:auto;background:light-dark(#fff,#27282b);color:light-dark(#242424,#f4f4f5);border:1px solid light-dark(#dedee2,#48494e);box-shadow:0 5px 22px #0002;border-radius:12px;font:13px/1.4 -apple-system,BlinkMacSystemFont,sans-serif}
    .bar{display:flex;align-items:center;padding:3px 5px;gap:2px;height:38px;white-space:nowrap;max-width:calc(100vw - 12px)}
    button,select{font:inherit;color:inherit}button{appearance:none;border:0;background:transparent;cursor:default;border-radius:7px;min-height:30px;padding:4px 8px;display:inline-flex;align-items:center;justify-content:center;gap:6px}button:hover{background:light-dark(#f0f0f3,#ffffff16)}button:disabled{opacity:.38}button:focus-visible,textarea:focus-visible,input:focus-visible,select:focus-visible,[contenteditable]:focus-visible{outline:2px solid #0a84ff;outline-offset:-2px}
    .icon{width:30px;padding:5px}.icon img{width:19px;height:19px;border-radius:50%;object-fit:contain}button svg{width:19px;height:19px;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}.brand{font-weight:700;color:light-dark(#26796c,#69cab4)}.separator{width:1px;height:19px;background:light-dark(#ebebed,#ffffff20);margin:0 3px;flex-shrink:0}
    @media(max-width:420px){.bar>.brand,.bar>.brand+.separator{display:none}.bar{gap:0;padding:3px}.bar button{padding:4px 5px}.bar .icon{width:27px}.bar .separator{margin:0 1px}}
    .menu{z-index:3;max-height:calc(100vh - 16px);overflow:auto;padding:5px;min-width:260px;max-width:calc(100vw - 16px)}.menu button{display:flex;width:100%;justify-content:space-between;text-align:left;padding:6px 10px}.menu kbd{font:11px -apple-system,BlinkMacSystemFont,sans-serif;color:light-dark(#777,#aaa);margin-left:22px}.heading{font-weight:600;padding:6px 10px}.hint{font-size:11px;color:light-dark(#6c6c72,#b7b7bd);line-height:1.4}
    .preview{z-index:2;width:min(470px,calc(100vw - 16px));padding:13px;max-height:calc(100vh - 16px);overflow:auto}.top,.bottom,.formats,.request{display:flex;gap:6px;align-items:center}.top{justify-content:space-between}.top strong{font-size:13px}.draft{display:block;white-space:pre-wrap;overflow:auto;min-height:88px;max-height:min(280px,40vh);padding:10px;margin:10px 0;border:1px solid light-dark(#ddd,#555);border-radius:8px;overflow-wrap:anywhere;font:14px/1.5 -apple-system,BlinkMacSystemFont,sans-serif}.draft:empty:before{content:'Введи текст';color:#888}.draft p{margin:0 0 8px}.draft ul,.draft ol{padding-left:23px}.draft input{pointer-events:none}.bottom{justify-content:flex-end;margin-top:9px;flex-wrap:wrap}.primary{background:#0069d9!important;color:#fff}.message{margin-top:7px;max-height:65px;overflow:auto}.formats{border-bottom:1px solid light-dark(#eee,#555);padding:6px 0;flex-wrap:wrap}.formats button{min-width:27px}.formats select{border:1px solid light-dark(#ddd,#555);border-radius:5px;max-width:150px;background:transparent;padding:4px}.request{margin-top:8px}.request input{font:13px -apple-system,BlinkMacSystemFont,sans-serif;flex:1;min-width:0;background:transparent;color:inherit;border:1px solid light-dark(#ddd,#555);border-radius:6px;padding:7px}.progress{display:inline-block;width:10px;height:10px;border:2px solid #0a84ff50;border-top-color:#0a84ff;border-radius:50%;animation:spin .8s linear infinite;margin-right:5px}@keyframes spin{to{transform:rotate(360deg)}}@media(prefers-reduced-motion:reduce){.progress{animation:none}}
  `);
  shadow.adoptedStyleSheets = [css];
  const make = (tag, cls, text) => {const e=document.createElement(tag);if(cls)e.className=cls;if(text)e.textContent=text;return e;};
  const bar=make('div','surface bar');bar.setAttribute('role','toolbar');bar.setAttribute('aria-label','Действия с выделенным текстом');bar.hidden=true;
  const menu=make('div','surface menu');menu.setAttribute('role','menu');menu.hidden=true;
  const preview=make('div','surface preview');preview.setAttribute('role','dialog');preview.setAttribute('aria-label','Редактирование текста');preview.hidden=true;
  shadow.append(bar,menu,preview);
  let current=null,sequence=0,locked=false,busy=false,options=config,mode='style',message='',history=[],historyIndex=-1,internalEdit=false,raf=0;
  const native=(action,extra={})=>{
    if(!current)return;
    const binding=globalThis[config.binding];
    if(typeof binding==='function')binding(JSON.stringify({nonce:config.nonce,token:current.token,action,...extra}));
  };
  const svgPaths={edit:'M4 20l4-1L20 7l-4-4L4 15v5 M14 5l4 4',search:'M15.5 15.5L21 21 M18 10a8 8 0 1 1-16 0 8 8 0 0 1 16 0',copy:'M9 8V3h11v13h-5 M4 8h11v13H4z',more:'M12 5h.01 M12 12h.01 M12 19h.01',close:'M5 5l14 14 M19 5L5 19',chat:'M11.217 19.384a3.501 3.501 0 0 0 6.783 -1.217v-5.167l-6 -3.35 M5.214 15.014a3.501 3.501 0 0 0 4.446 5.266l4.34 -2.534v-6.946 M6 7.63c-1.391 -.236 -2.787 .395 -3.534 1.689a3.474 3.474 0 0 0 1.271 4.745l4.263 2.514l6 -3.348 M12.783 4.616a3.501 3.501 0 0 0 -6.783 1.217v5.067l6 3.45 M18.786 8.986a3.501 3.501 0 0 0 -4.446 -5.266l-4.34 2.534v6.946 M18 16.302c1.391 .236 2.787 -.395 3.534 -1.689a3.474 3.474 0 0 0 -1.271 -4.745l-4.308 -2.514l-5.955 3.42'};
  // ChatGPT mark: Tabler Icons brand-openai (MIT), see MiniApps/NOTICE.md.
  const icon=(name)=>{const s=document.createElementNS('http://www.w3.org/2000/svg','svg');s.setAttribute('viewBox','0 0 24 24');s.setAttribute('aria-hidden','true');const p=document.createElementNS(s.namespaceURI,'path');p.setAttribute('d',svgPaths[name]);s.append(p);return s;};
  const button=(parent,label,fn,{glyph,cls,shortcut}={})=>{
    const b=make('button',cls);b.type='button';b.title=label;b.setAttribute('aria-label',label);
    if(glyph)b.append(icon(glyph));if(!cls?.includes('icon'))b.append(make('span','',label));
    if(shortcut)b.append(make('kbd','',shortcut));
    b.addEventListener('pointerdown',e=>{if(e.isTrusted && parent!==preview)e.preventDefault();});
    b.addEventListener('click',e=>{if(e.isTrusted){e.preventDefault();e.stopPropagation();fn();}});parent.append(b);return b;
  };
  const hide=()=>{bar.hidden=menu.hidden=preview.hidden=true;locked=false;current=null;busy=false;
    // Keep idle browser controls out of the page's memory/form inspection.
    // Never remove light-DOM data that the author attached to our host.
    if(!host.childNodes.length)host.remove();
  };
  const separator=()=>bar.append(make('div','separator'));
  button(bar,'TAIGA',()=>openMenu('edit'),{cls:'icon brand'}).textContent='T';separator();
  const edit=button(bar,'Редактировать',()=>openMenu('edit'),{glyph:'edit'});separator();
  button(bar,'Найти в Яндексе',()=>native('search'),{glyph:'search',cls:'icon'});
  button(bar,'Спросить ChatGPT',()=>rewrite('ask'),{glyph:'chat',cls:'icon'});separator();
  button(bar,'Копировать',()=>native('copy'),{glyph:'copy',cls:'icon'});separator();
  button(bar,'Меню',()=>openMenu('more'),{glyph:'more',cls:'icon'});separator();
  button(bar,'Закрыть',()=>{native('close');hide();},{glyph:'close',cls:'icon'});
  const top=make('div','top');const title=make('strong','','Редактирование текста');top.append(title);button(top,'Закрыть',()=>{native('close');hide();},{glyph:'close',cls:'icon'});preview.append(top);
  const formats=make('div','formats');preview.append(formats);
  const draft=make('div','draft');draft.contentEditable='true';draft.spellcheck=true;draft.setAttribute('role','textbox');draft.setAttribute('aria-label','Редактируемый текст');draft.setAttribute('aria-multiline','true');preview.append(draft);
  const request=make('div','request'),prompt=make('input');prompt.placeholder='Что изменить в тексте?';prompt.setAttribute('aria-label','Свой запрос');request.append(prompt);button(request,'Отправить',()=>rewrite('custom',prompt.value));preview.append(request);
  const status=make('div','hint message');status.setAttribute('role','status');status.setAttribute('aria-live','polite');preview.append(status);
  const bottom=make('div','bottom');preview.append(bottom);
  const cancel=button(bottom,'Отменить запрос',()=>native('cancel'));
  button(bottom,'Оригинал',()=>{draft.textContent=current?.text??'';remember();});
  button(bottom,'Ещё вариант',()=>rewrite(mode,prompt.value));
  button(bottom,'Копировать',()=>native('copy',{draft:true}));
  const apply=button(bottom,'Заменить',()=>native('apply'),{cls:'primary'});
  function formatted(){return !!draft.querySelector('b,strong,i,em,u,s,ul,ol');}
  function remember(){if(internalEdit)return;const value=draft.innerHTML;if(history[historyIndex]===value)return;history=history.slice(0,historyIndex+1);history.push(value);if(history.length>80)history.shift();historyIndex=history.length-1;}
  function restore(delta){const i=historyIndex+delta;if(i<0||i>=history.length)return;historyIndex=i;internalEdit=true;draft.innerHTML=history[i];internalEdit=false;}
  function format(tag){
    const s=shadow.getSelection?.()??getSelection();if(!s?.rangeCount)return;const r=s.getRangeAt(0);if(!draft.contains(r.commonAncestorContainer))return;
    if(tag==='ul'||tag==='ol'){const list=make(tag),item=make('li');if(r.collapsed)item.append(document.createTextNode('\u200b'));else item.append(r.extractContents());list.append(item);r.insertNode(list);r.selectNodeContents(item);s.removeAllRanges();s.addRange(r);}
    else {const el=make(tag);if(r.collapsed)el.append(document.createTextNode('\u200b'));else el.append(r.extractContents());r.insertNode(el);r.selectNodeContents(el);s.removeAllRanges();s.addRange(r);}
    remember();draft.focus();
  }
  for(const [label,tag,letter] of [['Полужирный','b','B'],['Курсив','i','I'],['Подчёркнутый','u','U'],['Зачёркнутый','s','S'],['Маркированный список','ul','•'],['Нумерованный список','ol','1.']]) {
    const b=button(formats,label,()=>format(tag));b.textContent=letter;b.addEventListener('pointerdown',e=>{if(e.isTrusted)e.preventDefault();});
  }
  button(formats,'Отменить',()=>restore(-1)).textContent='↶';button(formats,'Повторить',()=>restore(1)).textContent='↷';
  const styles=make('select');styles.setAttribute('aria-label','Стиль текста');
  for(const [key,label] of [['style','Улучшить стиль'],['beautiful','Красиво'],['rephrase','Другими словами'],['concise','Кратко'],['simple','Проще'],['complex','Сложнее'],['formal','Более формально'],['casual','В разговорном стиле']]){const o=make('option','',label);o.value=key;styles.append(o);}
  styles.addEventListener('change',e=>{if(e.isTrusted)rewrite(styles.value);});formats.append(styles);
  menu.addEventListener('keydown',e=>{
    if(!e.isTrusted||!['ArrowDown','ArrowUp','Home','End'].includes(e.key))return;
    const buttons=[...menu.querySelectorAll('button:not(:disabled)')];if(!buttons.length)return;
    e.preventDefault();const index=buttons.indexOf(shadow.activeElement);buttons[e.key==='Home'?0:e.key==='End'?buttons.length-1:(index+(e.key==='ArrowDown'?1:-1)+buttons.length)%buttons.length].focus();
  });
  prompt.addEventListener('keydown',e=>{if(e.isTrusted&&e.key==='Enter'&&!e.isComposing&&!e.shiftKey){e.preventDefault();rewrite('custom',prompt.value);}});
  draft.addEventListener('input',()=>{remember();});
  draft.addEventListener('paste',e=>{if(!e.isTrusted)return;e.preventDefault();const s=shadow.getSelection?.()??getSelection();if(!s?.rangeCount)return;const r=s.getRangeAt(0);if(!draft.contains(r.commonAncestorContainer))return;r.deleteContents();const node=document.createTextNode(e.clipboardData.getData('text/plain'));r.insertNode(node);r.setStartAfter(node);r.collapse(true);s.removeAllRanges();s.addRange(r);remember();});
  draft.addEventListener('keydown',e=>{if(!e.isTrusted)return;if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='z'){e.preventDefault();restore(e.shiftKey?1:-1);}});
  function showPreview(){locked=true;menu.hidden=true;if(!preview.hidden){position();return;}preview.hidden=false;draft.textContent=current.text;history=[];historyIndex=-1;remember();apply.hidden=!current.editable;renderStatus();position();}
  function renderStatus(){status.replaceChildren();if(busy)status.append(make('span','progress'));status.append(document.createTextNode(message||'Правки — через временный чат ChatGPT. Замена текста только после проверки.'));draft.contentEditable=busy?'false':'true';apply.disabled=busy;cancel.hidden=!busy;}
  function rewrite(value,instruction='',language='русский'){
    if(busy||!current)return;
    menu.hidden=true;if(preview.hidden)showPreview();mode=value;message='Подготавливаю временный чат…';busy=true;title.textContent=value==='ask'?'ChatGPT':'Редактирование текста';renderStatus();
    native('rewrite',{mode:value,instruction,language});
  }
  function openMenu(kind){
    if(!current)return;locked=true;menu.replaceChildren();menu.hidden=false;
    const item=(label,fn,shortcut)=>button(menu,label,fn,{shortcut});
    if(kind==='edit'){
      item('Исправить ошибки',()=>rewrite('spelling'),'⌥⌘\'');item('Другими словами',()=>rewrite('rephrase'),'⌥⌘[');item('Улучшить стиль',()=>rewrite('style'),'⌥⌘]');item('Открыть в редакторе',()=>{showPreview();draft.focus();},'⌥⌘K');
    }else if(kind==='more'){
      item('Перевести',()=>openMenu('translate'),'⌥⌘T');item('Печать',()=>native('print'),'⌘P');item('Поиск по странице',()=>native('find'),'⌘F');item('Скрыть панель',()=>openMenu('hide'));
    }else if(kind==='translate'){
      for(const [label,language] of [['На русский','русский'],['На английский','английский'],['На немецкий','немецкий'],['На французский','французский'],['На испанский','испанский'],['На китайский','китайский']])item(label,()=>rewrite('translate','',language));
      const lang=make('input');lang.placeholder='Другой язык';lang.setAttribute('aria-label','Язык перевода');lang.style.cssText='font:inherit;padding:8px;width:100%;color:inherit;background:transparent;border:1px solid #8886;border-radius:5px';menu.append(lang);item('Перевести на выбранный язык',()=>{if(lang.value.trim())rewrite('translate','',lang.value);});
    }else{
      item('На два часа',()=>{native('hide',{duration:'twoHours'});hide();});item('На сегодня',()=>{native('hide',{duration:'today'});hide();});item('Навсегда на этом сайте',()=>{native('hide',{duration:'site'});hide();});item('Настройки',()=>native('settings'));
    }
    position();
  }
  function position(){
    if(!current)return;const r=globalThis.__taigaTextEditor?.rect();if(!r)return;
    const margin=7,left=Math.max(margin,Math.min(innerWidth-bar.offsetWidth-margin,r.x));
    const y=r.y>=48?r.y-44:Math.min(innerHeight-44,r.y+r.height+5);
    bar.style.left=left+'px';bar.style.top=Math.max(margin,y)+'px';
    const surface=!menu.hidden?menu:preview;
    const x=Math.max(margin,Math.min(innerWidth-surface.offsetWidth-margin,left));
    const below=y+42, height=surface.offsetHeight;
    surface.style.left=x+'px';surface.style.top=Math.max(margin,below+height<=innerHeight-margin?below:y-height-5)+'px';
  }
  function open(force=false){
    if(locked&&!force)return null;
    if(!force&&(!options.enabled||Date.now()<options.hiddenUntil||options.excludedHosts?.includes(location.hostname.toLowerCase())))return null;
    const result=captureText(config.nonce+':'+(++sequence),force);if(!result){if(!locked)hide();return null;}
    current=result;if(!host.isConnected)document.documentElement.append(host);if(force)locked=true;menu.hidden=preview.hidden=true;bar.hidden=false;edit.disabled=false;position();return result;
  }
  const selection=()=>{if(locked)return;if(raf)cancelAnimationFrame(raf);raf=requestAnimationFrame(()=>{raf=0;open(false);});};
  const pointer=e=>{if(!e.isTrusted||e.composedPath().includes(host))return;if(locked){native('close');hide();}selection();};
  const key=e=>{
    if(!e.isTrusted)return;
    if(e.key==='Escape'){native('close');hide();return;}
    if(e.type==='keydown'&&e.altKey&&e.metaKey&&!e.shiftKey){
      const action={Quote:'spelling',BracketLeft:'rephrase',BracketRight:'style',KeyK:'editor',KeyT:'translate'}[e.code]??{"'":'spelling','[':'rephrase',']':'style',k:'editor',t:'translate'}[e.key.toLowerCase()];
      if(action){if(!current)open(true);if(current){e.preventDefault();e.stopPropagation();if(action==='editor')showPreview();else if(action==='translate')openMenu('translate');else rewrite(action);}return;}
    }
    if(!locked)selection();
  };
  const scroll=()=>{if(!current)return;if(!locked){hide();return;}if(raf)cancelAnimationFrame(raf);raf=requestAnimationFrame(()=>{raf=0;position();});};
  document.addEventListener('selectionchange',selection);document.addEventListener('pointerup',pointer,true);document.addEventListener('keyup',key,true);document.addEventListener('keydown',key,true);document.addEventListener('scroll',scroll,true);addEventListener('resize',scroll);
  globalThis.__taigaTextTools={nonce:config.nonce,
    configure(next){options=next;if(!next.enabled||Date.now()<next.hiddenUntil||next.excludedHosts?.includes(location.hostname.toLowerCase()))hide();},
    open(force=true){return open(force);},
    snapshot(token){return globalThis.__taigaTextEditor?.token===token?globalThis.__taigaTextEditor.snapshot():null;},
    draft(token){return current?.token===token?{text:draft.innerText,html:formatted()?draft.innerHTML:''}:null;},
    present(){if(current){showPreview();draft.focus();}},
    dismiss(token){if(current?.token===token)hide();},
    update(token,result){if(current?.token!==token)return false;if(typeof result.text==='string'){draft.textContent=result.text;remember();}busy=result.busy===true;message=result.message??'';renderStatus();position();return true;},
    dispose(){if(raf)cancelAnimationFrame(raf);document.removeEventListener('selectionchange',selection);document.removeEventListener('pointerup',pointer,true);document.removeEventListener('keyup',key,true);document.removeEventListener('keydown',key,true);document.removeEventListener('scroll',scroll,true);removeEventListener('resize',scroll);host.remove();delete globalThis.__taigaTextTools;},
    inspect(){return {visible:!bar.hidden,preview:!preview.hidden,menu:menu.hidden?[]:[...menu.querySelectorAll('button')].map(e=>e.textContent),busy};}
  };
  selection();
})
