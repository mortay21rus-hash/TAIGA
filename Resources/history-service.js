(async config => {
  if (location.protocol !== 'chrome:' || location.hostname !== 'history') throw new Error('Local history document is not ready');
  const key = Symbol.for('taiga.localHistory');
  let service = globalThis[key];
  if (!service) {
    const api = await import('chrome://resources/cr_components/history/history.mojom-webui.js');
    service = {handler: api.PageHandler.getRemote(), router: new api.PageCallbackRouter()};
    service.handler.setPage(service.router.$.bindNewPipeAndPassRemote());
    Object.defineProperty(globalThis, key, {value: service, configurable: true});
  }
  function rows(response) { return response.results?.value ?? []; }
  function removals(row) {
    const value = row.allTimestamps;
    return (value instanceof Map ? [...value.entries()] : Object.entries(value ?? {}))
      .map(([url, timestamps]) => ({url, timestamps: timestamps.filter(Number.isFinite)}))
      .filter(item => item.url && item.timestamps.length);
  }
  try {
    if (config.operation === 'remove') {
      await service.handler.removeVisits(config.items);
      const targets = new Map(config.items.map(item => [item.url, new Set(item.timestamps)]));
      const earliest = Math.min(...config.items.flatMap(item => item.timestamps));
      // The native completion callback has no success flag. Check actual visits
      // before claiming deletion; an unfiltered query also covers encoded URLs.
      let response = await service.handler.queryHistory('', 200, earliest - 1, true, true);
      for (let page = 0; page < 50; page++) {
        const result = response?.results;
        if (typeof result?.info?.finished !== 'boolean' || !Array.isArray(result.value)) break;
        for (const row of result.value) {
          for (const item of removals(row)) {
            const expected = targets.get(item.url);
            if (expected && item.timestamps.some(time => expected.has(time))) throw new Error('Не удалось удалить запись истории');
          }
        }
        // A bounded query can exhaust its date range before reaching the beginning of history.
        if (result.info.finished || result.value.length === 0) return {removed: true};
        if (page === 49) break;
        response = await service.handler.queryHistoryContinuation();
      }
      throw new Error('Не удалось подтвердить изменение истории. Обнови список.');
    }
    const response = await service.handler.queryHistory(config.query, config.limit, config.since ?? null, true, true);
    return rows(response).map(row => ({url: row.url, title: row.title || row.url,
      lastVisitTime: Number.isFinite(row.time) ? row.time : null,
      dayLabel: row.dateRelativeDay || row.dateShort || '', removals: removals(row)}));
  } catch (error) { delete globalThis[key]; throw error; }
})
