#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
bool TAHandleKey(int key, int modifiers);
void TAInstall(void *window);
void TAEvent(const char *json);
void TAWantsQuit(void);
void TAWillExit(void);
void TAEngineCreate(const char *tab, const char *profile, const char *url, const char *generation);
void TAEngineCreateWithNavigation(const char *tab, const char *profile, const char *url, const char *generation, const char *navigation);
bool TAEngineSaveSessionStorageTabs(const char *profile, const char *tabs);
bool TAEngineIsPrivateContext(const char *profile);
// Caller frees the returned UTF-8 buffer, or receives null.
char *TAEngineCopyNavigation(const char *tab);
char *TAEngineCopyBeforeUnload(const char *tab, const char *generation);
bool TAEngineRespondBeforeUnload(const char *tab, const char *generation, const char *dialog, bool accept);
int TAEngineNavigationCount(const char *tab, const char *expectedURL);
bool TAEngineDiscardInactive(const char *tab, const char *generation, const char *expectedURL, int entryCount, const char *frameProof, int request);
bool TAEngineFreezeInactive(const char *tab, const char *generation, const char *expectedURL, int entryCount, const char *frameProof, int request);
void TAEngineWakeDiscarded(const char *tab, const char *expectedURL, int request);
void TAEngineSelect(const char *tab, const char *wakeURL, int wakeRequest);
void TAEngineHideEmbeddedSurfaces(void);
void TAEngineSetEmbeddedOcclusion(bool occluded);
bool TAEngineAwaitsFirstEmbeddedShow(const char *tab);
bool TAEnginePointerSurfaceIsHidden(const char *tab);
void TAEngineExitPageFullscreen(const char *tab);
void TAEngineNavigate(const char *tab, const char *url);
void TAEngineFind(const char *tab, const char *query, bool forward, bool next);
void TAEngineAction(const char *tab, int action);
void TAEngineSetDeveloperTheme(bool dark);
bool TAEngineDeveloperTools(const char *tab, int operation, int x, int y);
bool TAEngineHasDeveloperTools(const char *tab);
void TAEngineSetSearchProvider(const char *profile, int provider);
char *TAEngineCopySearchTemplate(const char *profile);
char *TAEngineCopyDownloadPreferences(const char *profile);
char *TAEngineUpdateDownloadPreferences(const char *profile, const char *json);
char *TAEngineCopyContentDefaults(const char *profile);
bool TAEngineSetContentDefault(const char *profile, const char *key, const char *value);
char *TAEngineCopyFontPreferences(const char *profile);
char *TAEngineCopyPagePreferences(const char *profile);
char *TAEngineUpdatePagePreferences(const char *profile, const char *json);
bool TAEngineSetFontPreference(const char *profile, const char *key, int value);
char *TAEngineCopyPageInformation(const char *tab);
char *TAEngineCopySitePermissions(const char *tab, const char *generation);
char *TAEngineCopyAppLinks(const char *profile);
bool TAEngineResetAppLink(const char *profile, const char *origin, const char *scheme);
bool TAEngineSetSitePermission(const char *tab, const char *generation, const char *origin, const char *key, const char *value);
void TAEngineSetAudioMuted(const char *tab, bool muted);
bool TAEngineStartTaskMonitor(void);
void TAEngineStopTaskMonitor(void);
char *TAEngineCopyTasks(void);
bool TAEngineEndTask(const char *task);
void TAEngineFocus(const char *tab);
void TAEngineSuspend(const char *tab);
void TAEngineClose(const char *tab);
void TAEnginePlace(const char *tab, double x, double y, double w, double h, bool visible);
void TAEngineDevTools(const char *tab, int request, const char *method, const char *params);
void TAEngineDevToolsSession(const char *tab, int request, const char *session, const char *method, const char *params);
bool TAEngineStartOfflineTranslation(const char *job, const char *paths, const char *request);
void TAEngineCancelOfflineTranslation(const char *job);
void TAEngineQuit(void);
bool TAEngineOwnsSurface(void *window);
bool TAEngineKeychainUIBlocked(void);
// These operate on the browser UI thread. An invalid list preserves the prior one.
int TAEngineReplaceThreatDomains(const char *bytes, int length);
void TAEngineClearThreatDomains(void);
int TAEngineReplaceTrackerDomains(const char *bytes, int length);
void TAEngineClearTrackerDomains(void);
// Caller frees the UTF-8 string. A null result keeps the original address.
char *TAEngineCleanLink(const char *url);
int TAEngineAuthorizeUpdate(const char *path);
bool TAEngineDownloadAction(const char *profile, int id, int action);
#ifdef __cplusplus
}
#endif
