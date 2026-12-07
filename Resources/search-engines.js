(async function(command) {
 'use strict';
 if (location.origin !== 'chrome://settings') throw new Error('Неверный экран настроек');
 const {sendWithPromise} = await import('chrome://resources/js/cr.js');
 async function list() {
  const value = await sendWithPromise('getSearchEnginesList');
  const rows = Object.values(value).flat();
  if (rows.length > 2000) throw new Error('Слишком большой список поисковых систем');
  return [...new Map(rows.map(row => [row.id, row])).values()];
 }
 let rows = await list();
 if (command.operation === 'list') return rows;
 const row = rows.find(row => row.id === command.id);
 if (command.operation !== 'add') {
  if (!row || !command.expected || ['name','keyword','url'].some(key => row[key] !== command.expected[key]))
   throw new Error('Список поисковых систем изменился. Обнови настройки.');
 }
 switch (command.operation) {
  case 'default':
   if (!row.default) {
    if (!row.canBeDefault) throw new Error('Нельзя выбрать эту поисковую систему');
    chrome.send('setDefaultSearchEngine', [row.id, 2, null]);
   }
   break;
  case 'remove':
   if (!row.canBeRemoved || row.default) throw new Error('Эту поисковую систему нельзя удалить');
   chrome.send('removeSearchEngine', [row.id]); break;
  case 'add':
  case 'edit': {
   if (command.operation === 'edit' && (!row.canBeEdited || (row.urlLocked && row.url !== command.url)))
    throw new Error('Эта поисковая система ограничивает редактирование');
   chrome.send('searchEngineEditStarted', [command.operation === 'add' ? 0 : row.id]);
   try {
    let keyword = command.keyword ?? row?.keyword ?? new URL(command.url.replaceAll('%s','query').replaceAll('{searchTerms}','query')).hostname;
    if (command.operation === 'add' && command.keyword === undefined) {
     for (let attempt=0; attempt<4; ++attempt) {
      if (await sendWithPromise('validateSearchEngineInput','keyword',keyword)) break;
      keyword = new URL(command.url.replaceAll('%s','query').replaceAll('{searchTerms}','query')).hostname + '-' + Math.random().toString(36).slice(2,10);
     }
    }
    for (const [field, value] of [['searchEngine',command.name],['keyword',keyword],['queryUrl',command.url]]) {
     if (!await sendWithPromise('validateSearchEngineInput',field,value)) throw new Error(field === 'searchEngine' ? 'Проверь название поиска' : field === 'queryUrl' ? 'Проверь адрес поиска с %s вместо запроса' : 'Не удалось выбрать уникальный ключ поисковой системы');
    }
    chrome.send('searchEngineEditCompleted', [command.name, keyword, command.url]);
    rows = await list();
    if (!rows.some(item => item.name === command.name && item.keyword === keyword && (command.operation !== 'edit' || item.id === row.id)))
     throw new Error('Поисковая система не была сохранена');
   } catch (error) { chrome.send('searchEngineEditCancelled'); throw error; }
   break;
  }
  default: throw new Error('Неизвестное действие поиска');
 }
 rows = await list();
 if (command.operation === 'default' && !rows.some(item => item.id === row.id && item.default)) throw new Error('Поиск по умолчанию не изменился');
 if (command.operation === 'remove' && rows.some(item => item.id === row.id)) throw new Error('Поисковая система не была удалена');
 return rows;
})
