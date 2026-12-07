// TAIGA's initial video mode is manual. Keep every unrelated VOT setting.
const pending = new WeakMap();
export function initializeManualVideoTranslation(storage) {
  let request = pending.get(storage);
  if (!request) {
    request = (async () => {
      const saved = await storage.get({taigaManualVideoPreferenceVersion: 0});
      if (!(Number(saved.taigaManualVideoPreferenceVersion) >= 1)) {
        await storage.set({autoTranslate: false, taigaManualVideoPreferenceVersion: 1});
      }
    })().catch(error => { pending.delete(storage); throw error; });
    pending.set(storage, request);
  }
  return request;
}
