// CEF bootstrap follows cefsimple, Copyright (c) 2013 The CEF Authors.
// CEF-derived portions: BSD license, see Resources/CEF-LICENSE.txt.
#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include "Engine.h"
#include "SafeStorage.h"
#include "InstanceLock.h"
#include "ExternalProtocol.h"
#include "ThreatDomains.h"
#include "PrivacyLinks.h"
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_client.h"
#include "include/cef_resource_bundle_handler.h"
#include "include/cef_parser.h"
#include "include/cef_image.h"
#include "include/cef_navigation_entry.h"
#include "include/cef_task_manager.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_resource_request_handler.h"
#include "include/cef_process_message.h"
#include <set>
#include "include/cef_devtools_message_observer.h"
#include "include/views/cef_browser_view.h"
#include "include/views/cef_window.h"
#include "include/views/cef_fill_layout.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"
#include "include/wrapper/cef_stream_resource_handler.h"
#include <cstdlib>
#include <cerrno>
#include <cmath>
#include <charconv>
#include <cstring>
#include <fcntl.h>
#include <limits.h>
#include <map>
#include <mutex>
#include <string>
#include <string_view>
#include <utility>
#include <sys/stat.h>
#include <unistd.h>

static NSString *privateSupport;
static bool IsPrivateSession() { return privateSupport != nil; }

// Resolve once, before AppKit or Chromium has cached the application locale.
// A disposable Development profile never writes the user's language settings.
static bool EnglishUI() {
 static const bool english=[] {
  NSString *suite=NSProcessInfo.processInfo.environment[@"TAIGA_DEFAULTS_SUITE"];
  NSUserDefaults *defaults=suite.length?[[NSUserDefaults alloc] initWithSuiteName:suite]:NSUserDefaults.standardUserDefaults;
  return [[defaults stringForKey:@"TAIGA.interfaceLanguage"] isEqualToString:@"en"] == YES;
 }();
 return english;
}
static NSString *DialogText(NSString *source) {
 return EnglishUI()?[NSBundle.mainBundle localizedStringForKey:source value:source table:nil]:source;
}
// A unique, owned root contains CEF's installation metadata only. OTR request
// contexts keep website storage in memory. Never delete an arbitrary env path.
struct PrivateRoot {
 bool owned=false;
 ~PrivateRoot() {
  if(owned&&privateSupport) [[NSFileManager defaultManager] removeItemAtPath:privateSupport error:nil];
 }
};

static void Emit(NSDictionary *d) {
 NSData *data=[NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
 if(data) TAEvent([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
}
static NSString *SupportDirectory() {
 if(privateSupport)return privateSupport;
 NSString *override=NSProcessInfo.processInfo.environment[@"TAIGA_DATA_DIR"];
 if(override.length)return override.stringByStandardizingPath;
 NSString *name=[NSBundle.mainBundle objectForInfoDictionaryKey:@"TAIGASupportFolder"];
 if(!name.length)name=[NSBundle.mainBundle.bundleIdentifier hasSuffix:@".dev"]?@"TAIGA Development":@"TAIGA";
 return [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,NSUserDomainMask,YES).firstObject stringByAppendingPathComponent:name];
}
static bool IsIsolatedMaintenanceLaunch() {
 NSDictionary *environment=NSProcessInfo.processInfo.environment;
 return [environment[@"TAIGA_DEFAULTS_SUITE"] hasPrefix:@"app.taiga.qa."]&&
        [environment[@"TAIGA_DATA_DIR"] isAbsolutePath];
}
static bool EngineFeature(NSString *name) {
 if(IsPrivateSession()&&[@[@"nativeSessionRestore",@"sessionStorageRestore",@"persistentExtensions",@"nativeExtensionWindows",@"nativeExtensionNetwork"] containsObject:name])return false;
 static NSDictionary *features;static dispatch_once_t once;
 dispatch_once(&once,^{NSData *data=[NSData dataWithContentsOfFile:[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"engine.json"]];id value=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;features=[value isKindOfClass:NSDictionary.class]&&[value[@"features"] isKindOfClass:NSDictionary.class]?value[@"features"]:@{};});
 return [features[name] boolValue];
}
static void RegisterNationalTLSRoot(CefRawPtr<CefPreferenceRegistrar> registrar) {
 // https://gu-st.ru/content/lending/russian_trusted_root_ca_pem.crt (DER encoding).
 static constexpr unsigned char fingerprint[] = {
  0xd2, 0x6d, 0x2d, 0x02, 0x31, 0xb7, 0xc3, 0x9f, 0x92, 0xcc, 0x73, 0x85, 0x12, 0xba, 0x54, 0x10,
  0x35, 0x19, 0xe4, 0x40, 0x5d, 0x68, 0xb5, 0xbd, 0x70, 0x3e, 0x97, 0x88, 0xca, 0x8e, 0xcf, 0x31
 };
 NSURL *resource = [NSBundle.mainBundle URLForResource:@"RussianTrustedRootCA" withExtension:@"der"];
 NSData *certificate = resource ? [NSData dataWithContentsOfURL:resource] : nil;
 unsigned char digest[CC_SHA256_DIGEST_LENGTH];
 if (!certificate.length || certificate.length > UINT32_MAX ||
     !CC_SHA256(certificate.bytes, static_cast<CC_LONG>(certificate.length), digest) ||
     std::memcmp(digest, fingerprint, sizeof(digest)) != 0) {
  NSLog(@"Bundled Russian Trusted Root CA is missing or has an invalid fingerprint");
  return;
 }
 // Chromium verifies the whole chain. This default lives in the app and
 // leaves the keychain and any explicit profile or managed preferences intact.
 const char *name = "certificates.ca_certificates";
 auto value = registrar->GetDefaultPreference(name);
 auto anchors = value ? value->GetList() : nullptr;
 CefString error;
 if (!anchors || !anchors->SetString(anchors->GetSize(), [certificate base64EncodedStringWithOptions:0].UTF8String) ||
     !registrar->SetDefaultPreference(name, value, error)) {
  NSLog(@"Could not register bundled Russian Trusted Root CA: %s", error.ToString().c_str());
 }
}
static NSWindow *BrowserNativeWindow(CefRefPtr<CefBrowser> browser) {
 if(!browser)return nil;NSView *view=(__bridge NSView*)browser->GetHost()->GetWindowHandle();return view.window;
}
static NSString *S(const std::string &v) { return [NSString stringWithUTF8String:v.c_str()] ?: @""; }
static constexpr std::string_view YandexTLSOffer = "https://ya.ru/project/browser/error3/index_pp_bro_dencoder?";

static bool IsYandexSearch(const CefString &address) {
 const auto url = address.ToString();
 return url.starts_with("https://yandex.ru/search/?") || url.starts_with("https://ya.ru/search/?");
}

static std::string YandexSearchResult(const std::string &address) {
 if (!address.starts_with(YandexTLSOffer)) return {};
 NSURLComponents *offer = [NSURLComponents componentsWithString:S(address)];
 NSString *target = nil;
 bool fromSearch = false;
 for (NSURLQueryItem *item in offer.queryItems) {
  if ([item.name isEqualToString:@"from"]) {
   if (fromSearch || ![item.value isEqualToString:@"serp_land_no_serts"]) return {};
   fromSearch = true;
  } else if ([item.name isEqualToString:@"utm_term"]) {
   if (target || !item.value.length) return {};
   target = item.value;
  }
 }
 if (!fromSearch || ![target hasPrefix:@"https://"] ||
     [target rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return {};
 CefURLParts result;
 if (!CefParseURL(target.UTF8String, result) || result.username.length || result.password.length ||
     !result.host.length || CefString(&result.scheme) != "https") return {};
 auto url = CefString(&result.spec).ToString();
 return url.starts_with(YandexTLSOffer) ? std::string{} : url;
}

static std::string WebHost(const std::string& address) {
 CefURLParts parts;
 if (!CefParseURL(address, parts) || !parts.host.length) return {};
 const CefString scheme(&parts.scheme);
 if (scheme != "http" && scheme != "https") return {};
 return CefString(&parts.host).ToString();
}
char *TAEngineCleanLink(const char *url) {
 if (!url) return nullptr;
 const std::string address(url);
 auto cleaned = TAPrivacy::CleanLink(address, WebHost(address));
 return cleaned ? strdup(cleaned->c_str()) : nullptr;
}

static std::mutex trackerDomainsMutex;
static std::optional<TAThreat::Domains> trackerDomains;
int TAEngineReplaceTrackerDomains(const char *bytes, int length) {
 if (!bytes || length <= 0 || length > TAThreat::maximumBytes) return 0;
 auto parsed = TAThreat::Domains::Parse(std::string_view(bytes, length), true);
 if (!parsed) return 0;
 std::lock_guard lock(trackerDomainsMutex);
 trackerDomains = std::move(parsed);
 return trackerDomains->Count();
}
void TAEngineClearTrackerDomains() {
 std::lock_guard lock(trackerDomainsMutex);
 trackerDomains.reset();
}

class PrivacyRequest final : public CefResourceRequestHandler {
 const std::optional<std::string> destination_;
 public:
 explicit PrivacyRequest(std::optional<std::string> destination) : destination_(std::move(destination)) {}
 ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                 CefRefPtr<CefRequest> request, CefRefPtr<CefCallback>) override {
  if (!destination_) return RV_CANCEL;
  request->SetURL(*destination_);
  return RV_CONTINUE;
 }
 IMPLEMENT_REFCOUNTING(PrivacyRequest);
};

static CefRefPtr<CefResourceRequestHandler> ProtectRequest(
    CefRefPtr<CefRequest> request, const CefString& initiator) {
 if (initiator.ToString().starts_with("chrome-extension://")) return nullptr;
 const auto address = request->GetURL().ToString();
 if (request->GetResourceType() == RT_MAIN_FRAME) {
  if (request->GetMethod() != "GET" || address.find('?') == std::string::npos ||
      request->GetPostData()) return nullptr;
  auto cleaned = TAPrivacy::CleanLink(address, WebHost(address));
  if (cleaned) return new PrivacyRequest(std::move(cleaned));
  return nullptr;
 }
 const auto host = WebHost(address);
 if (host.empty()) return nullptr;
 {
  std::lock_guard lock(trackerDomainsMutex);
  if (!trackerDomains || !trackerDomains->Contains(host)) return nullptr;
 }
 auto owner = WebHost(request->GetFirstPartyForCookies().ToString());
 if (owner.empty()) owner = WebHost(initiator.ToString());
 if (owner.empty() || TAPrivacy::Domain(host, owner) || TAPrivacy::Domain(owner, host)) return nullptr;
 return new PrivacyRequest(std::nullopt);
}

static std::mutex threatDomainsMutex;
static std::optional<TAThreat::Domains> threatDomains;
int TAEngineReplaceThreatDomains(const char *bytes,int length) {
 if(!bytes||length<=0||length>TAThreat::maximumBytes)return 0;
 auto incoming=TAThreat::Domains::Parse(std::string_view(bytes,length));
 if(!incoming)return 0;
 std::lock_guard guard(threatDomainsMutex);
 threatDomains=std::move(incoming);
 return threatDomains->Count();
}
void TAEngineClearThreatDomains() {
 std::lock_guard guard(threatDomainsMutex);
 threatDomains.reset();
}
static std::string ListedThreatHost(const std::string &address) {
 std::lock_guard guard(threatDomainsMutex);
 if(!threatDomains)return {};
 CefURLParts parts;
 if(!CefParseURL(address,parts))return {};
 const auto scheme=CefString(&parts.scheme).ToString();
 if(scheme!="https"&&scheme!="http")return {};
 auto host=CefString(&parts.host).ToString();
 if(!threatDomains->Contains(host))return {};
 if(host.ends_with('.'))host.pop_back();
 return host;
}
static void ReportBlockedDownload(const std::string &profile,const std::string &host) {
 const auto owner=profile, listed=host;
 dispatch_async(dispatch_get_main_queue(), ^{
  Emit(@{@"event":@"threat_download",@"profile":S(owner),@"host":S(listed)});
 });
}
class DownloadThreatGuard final:public CefResourceRequestHandler {
 const std::string profile_;
 public:
 explicit DownloadThreatGuard(std::string profile):profile_(std::move(profile)) {}
 ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>,CefRefPtr<CefFrame>,
                                 CefRefPtr<CefRequest> request,CefRefPtr<CefCallback>) override {
  const auto listed=ListedThreatHost(request->GetURL().ToString());
  if(listed.empty())return RV_CONTINUE;
  ReportBlockedDownload(profile_,listed);
  return RV_CANCEL;
 }
 IMPLEMENT_REFCOUNTING(DownloadThreatGuard);
};
struct BeforeUnloadDialog {
 std::string id;
 NSAlert *__strong alert=nil;
 bool reload=false;
 bool responding=false;
};
struct TabHandle { CefRefPtr<CefBrowserView> view; CefRefPtr<CefRegistration> observer; CefRefPtr<CefWindow> window; std::string generation; bool closeRequested=false; CefRefPtr<CefBrowser> nativeBrowser; bool suspensionRequested=false; bool embeddedNative=false; bool awaitingFirstShow=false; BeforeUnloadDialog beforeUnload; };
static std::map<std::string,TabHandle> tabs;
static void AdoptExistingBrowser(CefRefPtr<CefBrowser>,std::string,std::string,std::string,std::string,bool);
static std::map<std::string,CefRefPtr<CefRequestContext>> contexts;
static std::map<std::string,int> desiredSearchProviders;
static std::map<std::string,bool> desiredTabMuted;
static CefRefPtr<CefTaskManager> taskMonitor;
static NSString *engineRoot;
static std::map<std::pair<std::string,int>,CefRefPtr<CefDownloadItemCallback>> activeDownloads;
static std::map<std::pair<std::string,int>,std::string> downloadNames;
static bool CanResumeInterruptedDownload(CefRefPtr<CefDownloadItem> item) {
 auto url=item->GetURL().ToString();
 if(url.rfind("http:",0)!=0&&url.rfind("https:",0)!=0)return false;
 // The pinned engine handles automatic retries before reporting the item as
 // interrupted. These are its remaining user-retry reasons. The callback
 // also checks the item's actual CanResume() state when invoked.
 switch(item->GetInterruptReason()) {
  case CEF_DOWNLOAD_INTERRUPT_REASON_USER_SHUTDOWN:
   return EngineFeature(@"resumableShutdown")&&!item->GetFullPath().empty();
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_FAILED:
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_ACCESS_DENIED:
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_NO_SPACE:
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_NAME_TOO_LONG:
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_TOO_LARGE:
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_TRANSIENT_ERROR:
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_TOO_SHORT:
  case CEF_DOWNLOAD_INTERRUPT_REASON_FILE_HASH_MISMATCH:
  case CEF_DOWNLOAD_INTERRUPT_REASON_NETWORK_FAILED:
  case CEF_DOWNLOAD_INTERRUPT_REASON_NETWORK_TIMEOUT:
  case CEF_DOWNLOAD_INTERRUPT_REASON_NETWORK_DISCONNECTED:
  case CEF_DOWNLOAD_INTERRUPT_REASON_NETWORK_SERVER_DOWN:
  case CEF_DOWNLOAD_INTERRUPT_REASON_SERVER_FAILED:
  case CEF_DOWNLOAD_INTERRUPT_REASON_SERVER_NO_RANGE:
  case CEF_DOWNLOAD_INTERRUPT_REASON_SERVER_UNREACHABLE:
  case CEF_DOWNLOAD_INTERRUPT_REASON_SERVER_CONTENT_LENGTH_MISMATCH:
  case CEF_DOWNLOAD_INTERRUPT_REASON_CRASH:
   return true;
  default: return false;
 }
}
static std::string ProfileFor(CefRefPtr<CefBrowser> browser) {
 auto context=browser->GetHost()->GetRequestContext();
 for(auto &[name,candidate]:contexts)if(candidate&&candidate->IsSame(context))return name;
 // A Chrome-created off-the-record or unmanaged context is not the personal
 // profile. Guessing here would persist its URLs in the ordinary session.
 return "";
}
static NSWindow *mainNative;
static NSString *const EmbeddedSurfaceIdentifierPrefix=@"app.taiga.browser.embedded-surface.";
static bool embeddedOccluded=false;
static bool EmbeddedSurfacesHidden() {
 return embeddedOccluded || NSApp.isHidden || !mainNative.isVisible || mainNative.isMiniaturized;
}
static std::string selected;
static bool quitting=false;
static bool loopEnding=false;
static std::map<int,CefRefPtr<CefBrowser>> liveBrowsers;
static std::set<int> developerBrowsers;
static bool developerDark=false;
static void StyleInspectorWindow(NSWindow *window) {
 if(![window.identifier isEqualToString:@"taiga.developer-tools"])return;
 window.appearance=[NSAppearance appearanceNamed:developerDark?NSAppearanceNameDarkAqua:NSAppearanceNameAqua];
 window.titlebarAppearsTransparent=YES;
 window.backgroundColor=developerDark?[NSColor colorWithSRGBRed:0.11 green:0.14 blue:0.19 alpha:1]
                                     :[NSColor colorWithSRGBRed:0.95 green:0.97 blue:1 alpha:1];
}
static void ApplyDeveloperTheme(CefRefPtr<CefFrame> frame) {
 if(!frame||!frame->IsMain()||!frame->GetURL().ToString().starts_with("devtools://devtools/"))return;
 StyleInspectorWindow(BrowserNativeWindow(frame->GetBrowser()));
 const std::string theme=developerDark?"dark":"light";
 frame->ExecuteJavaScript("document.documentElement.dataset.taigaTheme='"+theme+"';window.dispatchEvent(new Event('taiga-theme'));","",0);
}
void TAEngineSetDeveloperTheme(bool dark) {
 if(developerDark==dark)return;
 developerDark=dark;
 for(int id:developerBrowsers) {
  auto it=liveBrowsers.find(id);
  if(it!=liveBrowsers.end())ApplyDeveloperTheme(it->second->GetMainFrame());
 }
}
struct PopupBinding {
 std::string id,generation,profile,url,opener;
 bool transient=false,activate=true;
};
static std::set<std::string> readyContexts;
static constexpr char SessionStoragePreference[]="taiga.session_storage_tabs";
static std::map<std::string,std::vector<std::string>> savedStorageTabs;
static bool ValidStorageNamespace(const std::string &value) {
 if(value.size()!=36)return false;
 for(size_t i=0;i<value.size();++i) {
  if(i==8||i==13||i==18||i==23){if(value[i]!='_'&&value[i]!='-')return false;}
  else if(!((value[i]>='0'&&value[i]<='9')||(value[i]>='a'&&value[i]<='f')||(value[i]>='A'&&value[i]<='F')))return false;
 }
 return true;
}
static void CaptureStorageNamespace(CefRefPtr<CefBrowser> browser,const std::string &id,const std::string &generation);
static bool ApplyStorageTabs(CefRefPtr<CefRequestContext> context,const std::vector<std::string> &ids) {
 if(!context)return false;
 auto current=context->GetPreference(SessionStoragePreference);
 if(!current||current->GetType()!=VTYPE_DICTIONARY)return false;
 auto old=current->GetDictionary(),next=CefDictionaryValue::Create();
 std::set<std::string> namespaces;
 for(const auto &id:ids) {
  std::string space;
  if(old->HasKey(id)) {
   if(old->GetType(id)!=VTYPE_STRING)return false;
   space=old->GetString(id).ToString();
   if(!space.empty()&&(!ValidStorageNamespace(space)||!namespaces.insert(space).second))return false;
  }
  next->SetString(id,space);
 }
 auto value=CefValue::Create();value->SetDictionary(next);CefString error;
 if(!context->SetPreference(SessionStoragePreference,value,error))return false;
 // A popup can become durable only after being pinned. Capture its existing
 // opener-cloned namespace when it joins the saved set, rather than replacing it.
 for(const auto &id:ids)if(!old->HasKey(id)||old->GetString(id).empty()) {
  auto tab=tabs.find(id);if(tab==tabs.end())continue;
  auto browser=tab->second.nativeBrowser?tab->second.nativeBrowser:tab->second.view?tab->second.view->GetBrowser():nullptr;
  if(browser&&browser->GetHost()->GetRequestContext()->IsSame(context))CaptureStorageNamespace(browser,id,tab->second.generation);
 }
 return true;
}
struct Pending { std::string profile,url,generation,navigation; };
static std::map<std::string,Pending> pending;
static bool nativeReady=false;
#include "OfflineTranslationCEF.h"
static NSMutableArray<NSString*> *pendingSystemURLs;
static void OpenSystemURLs(NSArray<NSString*> *urls) {
 if(!pendingSystemURLs)pendingSystemURLs=[NSMutableArray array];
 [pendingSystemURLs addObjectsFromArray:urls];
 if(!nativeReady||!pendingSystemURLs.count)return;
 NSArray *batch=[pendingSystemURLs copy];[pendingSystemURLs removeAllObjects];
 Emit(@{@"event":@"open_urls",@"urls":batch});
}
static void OpenCommandLineURLs(CefRefPtr<CefCommandLine> command,const CefString &directory) {
 CefCommandLine::ArgumentList arguments;command->GetArguments(arguments);
 NSMutableArray<NSString*> *urls=[NSMutableArray array];
 NSString *base=directory.empty()?NSFileManager.defaultManager.currentDirectoryPath:S(directory.ToString());
 for(const auto &argument:arguments) {
  NSString *value=S(argument.ToString());if(!value.length||[value hasPrefix:@"-"])continue;
  NSURL *url=[NSURL URLWithString:value];
  if(!url.scheme.length)url=[NSURL fileURLWithPath:value.isAbsolutePath?value:[base stringByAppendingPathComponent:value]];
  if(url.absoluteString)[urls addObject:url.absoluteString];
 }
 OpenSystemURLs(urls);
}
@interface TAAppDelegate:NSObject<NSApplicationDelegate>
@end
@implementation TAAppDelegate
-(void)application:(NSApplication*)application openURLs:(NSArray<NSURL*>*)urls {
 NSMutableArray<NSString*> *values=[NSMutableArray array];
 for(NSURL *url in urls)if(url.absoluteString)[values addObject:url.absoluteString];
 OpenSystemURLs(values);
}
-(BOOL)applicationShouldHandleReopen:(NSApplication*)application hasVisibleWindows:(BOOL)visible {
 if(nativeReady)Emit(@{@"event":@"reopen_window"});return NO;
}
-(BOOL)applicationSupportsSecureRestorableState:(NSApplication*)application{return YES;}
@end
static TAAppDelegate *applicationDelegate;

class DevObserver: public CefDevToolsMessageObserver {
 std::string tab_,generation_;
 public: explicit DevObserver(std::string tab,std::string generation):tab_(tab),generation_(generation){}
 bool OnDevToolsMessage(CefRefPtr<CefBrowser> browser,const void *data,size_t size) override {
  std::string_view raw(static_cast<const char*>(data),size);
  if(raw.find("\"sessionId\"")==std::string_view::npos)return false;
  auto parsed=CefParseJSON(raw.data(),raw.size(),JSON_PARSER_RFC);
  if(!parsed||parsed->GetType()!=VTYPE_DICTIONARY)return false;
  auto message=parsed->GetDictionary();if(!message->HasKey("sessionId"))return false;
  if(message->HasKey("id")) {
   const bool success=!message->HasKey("error");auto payload=message->GetValue(success?"result":"error");
   const auto json=payload?CefWriteJSON(payload,JSON_WRITER_DEFAULT).ToString():"{}";
   OnDevToolsMethodResult(browser,message->GetInt("id"),success,json.data(),json.size());
  } else if(message->HasKey("method")) {
   auto params=message->GetValue("params");const auto json=params?CefWriteJSON(params,JSON_WRITER_DEFAULT).ToString():"{}";
   if(json.size()<=65536)Emit(@{@"event":@"devtools_event",@"tab":S(tab_),@"generation":S(generation_),@"method":S(message->GetString("method").ToString()),@"sessionId":S(message->GetString("sessionId").ToString()),@"payload":S(json)});
  }
  return true;
 }
 void OnDevToolsMethodResult(CefRefPtr<CefBrowser>,int id,bool success,const void *data,size_t size) override {
  NSString *payload=[[NSString alloc] initWithBytes:data length:size encoding:NSUTF8StringEncoding] ?: @"{}";
  Emit(@{@"event":@"devtools",@"tab":S(tab_),@"generation":S(generation_),@"id":@(id),@"success":@(success),@"payload":payload});
 }
 void OnDevToolsEvent(CefRefPtr<CefBrowser>,const CefString &method,const void *data,size_t size) override {
  if(size>65536)return;
  NSString *payload=[[NSString alloc] initWithBytes:data length:size encoding:NSUTF8StringEncoding]?:@"{}";
  Emit(@{@"event":@"devtools_event",@"tab":S(tab_),@"generation":S(generation_),@"method":S(method.ToString()),@"payload":payload});
 }
 IMPLEMENT_REFCOUNTING(DevObserver);
};

static void BindStorageNamespace(CefRefPtr<CefBrowser> browser,const std::string &id,const std::string &generation,const std::string &space) {
 auto tab=tabs.find(id);
 if(!ValidStorageNamespace(space)||tab==tabs.end()||tab->second.generation!=generation||tab->second.closeRequested)return;
 auto owned=tab->second.nativeBrowser?tab->second.nativeBrowser:tab->second.view?tab->second.view->GetBrowser():nullptr;
 if(!owned||!owned->IsSame(browser)||ProfileFor(browser).empty())return;
 auto context=browser->GetHost()->GetRequestContext();auto current=context->GetPreference(SessionStoragePreference);
 if(!current||current->GetType()!=VTYPE_DICTIONARY)return;
 auto next=current->GetDictionary()->Copy(false);
 if(!next->HasKey(id))return; // Transient and explicitly closed tabs are not durable.
 if(next->GetString(id).ToString()==space)return;
 CefDictionaryValue::KeyList keys;next->GetKeys(keys);
 for(const auto &key:keys)if(key.ToString()!=id&&next->GetType(key)==VTYPE_STRING&&next->GetString(key).ToString()==space)return;
 next->SetString(id,space);auto value=CefValue::Create();value->SetDictionary(next);CefString error;
 context->SetPreference(SessionStoragePreference,value,error);
}
static void CaptureStorageNamespace(CefRefPtr<CefBrowser> browser,const std::string &id,const std::string &generation) {
 if(!EngineFeature(@"sessionStorageRestore"))return;
 auto tab=tabs.find(id);if(tab==tabs.end()||tab->second.generation!=generation||tab->second.closeRequested)return;
 auto owned=tab->second.nativeBrowser?tab->second.nativeBrowser:tab->second.view?tab->second.view->GetBrowser():nullptr;
 if(!owned||!owned->IsSame(browser))return;
 auto params=CefDictionaryValue::Create();params->SetString("generation",generation);
 browser->GetHost()->ExecuteDevToolsMethod(0,"TAIGA.sessionStorageIdentity",params);
}
class RetainedDiscardResult: public CefDevToolsMessageObserver {
 std::string key_;
 public:
 explicit RetainedDiscardResult(std::string key):key_(std::move(key)){}
 int acceptedRequest=0;
 void OnDevToolsMethodResult(CefRefPtr<CefBrowser>,int id,bool success,const void *data,size_t size) override {
  if(!success)return;
  auto result=CefParseJSON(static_cast<const char*>(data),size,JSON_PARSER_RFC);
  if(result&&result->GetType()==VTYPE_DICTIONARY&&result->GetDictionary()->GetBool(key_))acceptedRequest=id;
 }
 IMPLEMENT_REFCOUNTING(RetainedDiscardResult);
};
class FaviconResult:public CefDownloadImageCallback {
 std::string tab_,generation_,page_;
 public: FaviconResult(std::string tab,std::string generation,std::string page):tab_(tab),generation_(generation),page_(page){}
 void OnDownloadImageFinished(const CefString&,int,CefRefPtr<CefImage> image) override {
  CEF_REQUIRE_UI_THREAD();
  if(!image||image->IsEmpty())return;
  int width=0,height=0;auto png=image->GetAsPNG(1.0f,true,width,height);
  if(!png||width>128||height>128||png->GetSize()>65536)return;
  NSMutableData *data=[NSMutableData dataWithLength:png->GetSize()];png->GetData(data.mutableBytes,data.length,0);
  Emit(@{@"event":@"favicon",@"tab":S(tab_),@"generation":S(generation_),@"pageURL":S(page_),@"data":[data base64EncodedStringWithOptions:0]});
 }
 IMPLEMENT_REFCOUNTING(FaviconResult);
};
class NavigationEntries final : public CefNavigationEntryVisitor {
 public:
 explicit NavigationEntries(bool readEntries):entries(readEntries?[NSMutableArray array]:nil),readEntries_(readEntries){}
 int selected=-1,total=0;
 NSMutableArray *__strong entries;
 bool Visit(CefRefPtr<CefNavigationEntry> entry,bool current,int index,int count) override {
  if(current)selected=index;
  total=count;
  if(!readEntries_)return true;
  const auto url=entry->GetDisplayURL().ToString();
  if(entry->HasPostData()||url.size()>4096){[entries addObject:NSNull.null];return true;}
  const auto title=entry->GetTitle().ToString();
  [entries addObject:@{@"url":S(url),@"title":title.size()<=512?S(title):@""}];
  return true;
 }
 private:
 const bool readEntries_;
 IMPLEMENT_REFCOUNTING(NavigationEntries);
};
static void PrepareAudioOutputComponent(const std::string& url) {
 if(!url.starts_with("https://")&&!url.starts_with("http://"))return;
 static dispatch_once_t once;
 dispatch_once(&once,^{
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
   // Core Audio may scan installed components on the first lookup.
   const AudioComponentDescription output{kAudioUnitType_Output,kAudioUnitSubType_HALOutput,
                                         kAudioUnitManufacturer_Apple,0,0};
   AudioComponentFindNext(nullptr,&output);
  });
 });
}

static NSString *AppLinkOrigin(const std::string &source) {
 CefURLParts parts;
 if (!CefParseURL(source, parts) || parts.username.length || parts.password.length) return nil;
 const auto scheme = CefString(&parts.scheme).ToString();
 const auto host = CefString(&parts.host).ToString();
 if (host.empty() || (scheme != "https" && !(scheme == "http" &&
     (host == "localhost" || host == "127.0.0.1" || host == "[::1]")))) return nil;
 auto origin = CefString(&parts.origin).ToString();
 if (origin.ends_with('/')) origin.pop_back();
 return origin.empty() ? nil : S(origin);
}

static bool IsAppLinkScheme(NSString *scheme) {
 if (!scheme.length || scheme.length > 64) return false;
 static NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789+.-"].invertedSet;
 return [scheme rangeOfCharacterFromSet:invalid].location == NSNotFound &&
  TAExternalProtocol::Classify(std::string(scheme.UTF8String) + ":") == TAExternalProtocol::Destination::Application;
}

static NSString *AppLinksPath(const std::string &profile) {
 if (IsPrivateSession() || (profile != "personal" && profile != "work" && profile != "agent")) return nil;
 return [SupportDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"app-links-%@.json", S(profile)]];
}

static NSDictionary *ReadAppLinks(const std::string &profile) {
 NSString *path = AppLinksPath(profile);
 if (!path) return nil;
 const int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
 if (fd < 0) return errno == ENOENT ? @{} : nil;
 NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
 const size_t limit = 16 * 1024 * 1024;
 struct stat status;
 if (fstat(fd, &status) != 0 || !S_ISREG(status.st_mode) || status.st_uid != getuid() ||
     status.st_size <= 0 || static_cast<uint64_t>(status.st_size) > limit) return nil;
 NSData *data = [file readDataUpToLength:limit + 1 error:nil];
 if (!data || data.length > limit) return nil;
 id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
 return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSDictionary *AppLinkRecord(const std::string &profile, NSString *origin, NSString *scheme) {
 if (!origin || !IsAppLinkScheme(scheme)) return nil;
 id site = ReadAppLinks(profile)[origin];
 if (![site isKindOfClass:NSDictionary.class]) return nil;
 id record = site[scheme];
 return [record isKindOfClass:NSDictionary.class] ? record : nil;
}

static bool SaveAppLink(const std::string &profile, NSString *origin, NSString *scheme, NSDictionary *record) {
 NSString *path = AppLinksPath(profile);
 if (!path || !origin || !IsAppLinkScheme(scheme)) return false;
 NSMutableDictionary *rules = [ReadAppLinks(profile) mutableCopy];
 if (!rules || (rules[origin] && ![rules[origin] isKindOfClass:NSDictionary.class])) return false;
 NSMutableDictionary *site = [rules[origin] mutableCopy] ?: [NSMutableDictionary dictionary];
 site[scheme] = record;
 rules[origin] = site;
 NSData *data = [NSJSONSerialization dataWithJSONObject:rules options:NSJSONWritingSortedKeys error:nil];
 if (!data) return false;
 NSString *temporary = [path.stringByDeletingLastPathComponent
  stringByAppendingPathComponent:[@".profile-write-" stringByAppendingString:NSUUID.UUID.UUIDString]];
 const int fd = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
 if (fd < 0) return false;
 NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
 const bool written = [file writeData:data error:nil] && [file synchronizeAndReturnError:nil];
 const bool closed = [file closeAndReturnError:nil];
 if (written && closed && rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) == 0) return true;
 unlink(temporary.fileSystemRepresentation);
 return false;
}

static NSString *ApplicationPath(NSURL *application) {
 return application.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
}

static NSString *SignedApplicationIdentity(NSURL *application) {
 SecStaticCodeRef rawCode = nullptr;
 if (!application || SecStaticCodeCreateWithPath((__bridge CFURLRef)application, kSecCSDefaultFlags, &rawCode) != errSecSuccess)
  return nil;
 id code = CFBridgingRelease(rawCode);
 CFDictionaryRef information = nullptr;
 if (SecStaticCodeCheckValidity((__bridge SecStaticCodeRef)code, kSecCSStrictValidate | kSecCSCheckAllArchitectures, nullptr) != errSecSuccess ||
     SecCodeCopySigningInformation((__bridge SecStaticCodeRef)code, kSecCSSigningInformation, &information) != errSecSuccess)
  return nil;
 NSDictionary *signing = CFBridgingRelease(information);
 NSData *hash = signing[(__bridge NSString *)kSecCodeInfoUnique];
 return [hash isKindOfClass:NSData.class] && hash.length ? [hash base64EncodedStringWithOptions:0] : nil;
}

char *TAEngineCopyAppLinks(const char *profile) {
 if (!profile) return nullptr;
 NSDictionary *library = ReadAppLinks(profile);
 if (!library) return nullptr;
 NSMutableArray *rows = [NSMutableArray array];
 for (NSString *origin in [[library allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
  if (![origin isEqualToString:AppLinkOrigin(origin.UTF8String)]) continue;
  id site = library[origin];
  if (![site isKindOfClass:NSDictionary.class]) continue;
  for (NSString *scheme in [[site allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
   id row = site[scheme];
   if (!IsAppLinkScheme(scheme) || ![row isKindOfClass:NSDictionary.class]) continue;
   NSString *state = row[@"state"];
   if (![state isEqual:@"imported"] && ![state isEqual:@"confirmed"]) continue;
   NSMutableDictionary *result = [@{@"origin":origin, @"scheme":scheme} mutableCopy];
   id path = row[@"application"];
   if ([state isEqual:@"confirmed"] && [path isKindOfClass:NSString.class])
    result[@"application"] = [path lastPathComponent].stringByDeletingPathExtension;
   [rows addObject:result];
  }
 }
 NSData *data = [NSJSONSerialization dataWithJSONObject:rows options:0 error:nil];
 NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
 return json.length ? strdup(json.UTF8String) : nullptr;
}

bool TAEngineResetAppLink(const char *profile, const char *originText, const char *schemeText) {
 if (!profile || !originText || !schemeText) return false;
 NSString *origin = S(originText), *scheme = S(schemeText);
 if (![origin isEqualToString:AppLinkOrigin(originText)]) return false;
 NSDictionary *record = AppLinkRecord(profile, origin, scheme);
 if (![record[@"state"] isEqual:@"imported"] && ![record[@"state"] isEqual:@"confirmed"]) return false;
 return SaveAppLink(profile, origin, scheme, @{@"state":@"reset"});
}

static void PrepareExtensionPreferences(CefRefPtr<CefRequestContext> context) {
 if(!EngineFeature(@"persistentExtensions"))return;
 auto enabled=CefValue::Create();enabled->SetBool(true);CefString error;
 if(!context->SetPreference("extensions.ui.developer_mode",enabled,error))
  Emit(@{@"event":@"error",@"tab":@"",@"value":S("Extension developer mode: "+error.ToString())});
}

class Client: public CefClient, public CefLifeSpanHandler, public CefDisplayHandler, public CefLoadHandler, public CefDownloadHandler, public CefKeyboardHandler, public CefJSDialogHandler, public CefRequestHandler, public CefFocusHandler, public CefFindHandler, public CefContextMenuHandler {
 std::string yandexSearchResult_;
 std::string tab_,generation_,initialURL_,opener_,initialNavigation_,developerOwner_;
 bool popup_=false,transient_=false,activate_=true;
 bool controlReadySent_=false;
 std::string profile_="personal";
 NSAlert *__strong unloadAlert_=nil;
 NSAlert *__strong protocolAlert_=nil;
 std::string protocolSource_;
 uint64_t navigationSequence_=0;
 uint64_t protocolRequest_=0;
 void Send(NSDictionary *event) { NSMutableDictionary *value=[event mutableCopy];value[@"generation"]=S(generation_);Emit(value); }
 void CancelProtocolDialog() {
  if(!protocolAlert_)return;
  NSAlert *alert=protocolAlert_;protocolAlert_=nil;protocolSource_.clear();
  [mainNative endSheet:alert.window returnCode:NSAlertSecondButtonReturn];
 }
 bool IsCurrentProtocolSource(CefRefPtr<CefBrowser> browser,CefRefPtr<CefFrame> frame,const std::string &source) const {
  const auto it=tabs.find(tab_);
  if(quitting||selected!=tab_||it==tabs.end()||it->second.generation!=generation_||it->second.closeRequested||
     !browser||!browser->IsValid()||!frame||!frame->IsValid()||frame->GetURL().ToString()!=source)return false;
  auto owned=it->second.view?it->second.view->GetBrowser():it->second.nativeBrowser;
  return owned&&owned->IsSame(browser);
 }
 void OpenApplication(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                      std::string source, NSURL *url, NSURL *application,
                      NSString *origin, NSString *identity = nil, NSDictionary *previous = nil) {
  NSString *path = ApplicationPath(application);
  NSURL *current = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:url];
  if (!path.length || ![path isEqualToString:ApplicationPath(current)] ||
      !IsCurrentProtocolSource(browser, frame, source)) return;
  auto profile = ProfileFor(browser);
  NSString *scheme = url.scheme.lowercaseString;
  NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
  configuration.allowsRunningApplicationSubstitution = NO;
  CefRefPtr<Client> owner(this);
  [NSWorkspace.sharedWorkspace openURLs:@[url] withApplicationAtURL:application configuration:configuration
    completionHandler:^(NSRunningApplication *running, NSError *error) {
   dispatch_async(dispatch_get_main_queue(), ^{
    if (!owner->IsCurrentProtocolSource(browser, frame, source)) return;
    if (error || !running) {
     owner->Send(@{@"event":@"error", @"tab":S(owner->tab_),
                   @"value":@"Не удалось открыть приложение для этой ссылки."});
    } else if (identity && [path isEqual:ApplicationPath(running.bundleURL)]) {
     NSDictionary *latest = AppLinkRecord(profile, origin, scheme);
     if (previous == latest || [previous isEqual:latest]) {
      if (!SaveAppLink(profile, origin, scheme, @{@"state":@"confirmed", @"application":path, @"codeHash":identity}))
       owner->Send(@{@"event":@"error", @"tab":S(owner->tab_), @"value":@"Не удалось сохранить выбор приложения."});
     }
    }
   });
  }];
 }

 void ShowApplicationDialog(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                            std::string source, NSURL *url, NSURL *application,
                            NSString *origin, NSDictionary *record) {
  NSAlert *alert = [[NSAlert alloc] init];
  protocolAlert_ = alert;
  protocolSource_ = source;
  NSButton *remember = nil;
  if (!application) {
   alert.messageText = DialogText(@"Нет приложения для этой ссылки");
   alert.informativeText = [NSString stringWithFormat:DialogText(@"Для ссылок «%@:» не найдено установленное приложение."), url.scheme];
   [alert addButtonWithTitle:DialogText(@"Остаться на странице")];
  } else {
   NSString *name = [NSFileManager.defaultManager displayNameAtPath:application.path].stringByDeletingPathExtension;
   alert.messageText = [NSString stringWithFormat:DialogText(@"Открыть %@?"), name];
   alert.informativeText = origin.length ?
    [NSString stringWithFormat:DialogText(@"Сайт %@ предлагает открыть ссылку %@: в приложении %@."), origin, url.scheme, name] :
    [NSString stringWithFormat:DialogText(@"Ссылка откроется в приложении %@."), name];
   [alert addButtonWithTitle:DialogText(@"Открыть приложение")];
   [alert addButtonWithTitle:DialogText(@"Остаться на странице")];
   if (origin && AppLinksPath(ProfileFor(browser))) {
    remember = [NSButton checkboxWithTitle:DialogText(@"Запомнить это приложение для сайта") target:nil action:nullptr];
    alert.accessoryView = remember;
   }
  }
  CefRefPtr<Client> owner(this);
  const auto request = protocolRequest_, sequence = navigationSequence_;
  [alert beginSheetModalForWindow:mainNative completionHandler:^(NSModalResponse response) {
   if (owner->protocolAlert_ != alert) return;
   owner->protocolAlert_ = nil;
   owner->protocolSource_.clear();
   if (!application || response != NSAlertFirstButtonReturn ||
       !owner->IsCurrentProtocolSource(browser, frame, source)) return;
   if (remember.state != NSControlStateValueOn) {
    owner->OpenApplication(browser, frame, source, url, application, origin);
    return;
   }
   dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *identity = SignedApplicationIdentity(application);
    dispatch_async(dispatch_get_main_queue(), ^{
     if (owner->protocolRequest_ != request || owner->navigationSequence_ != sequence ||
         !owner->IsCurrentProtocolSource(browser, frame, source)) return;
     if (!identity)
      owner->Send(@{@"event":@"error", @"tab":S(owner->tab_), @"value":@"Выбор не сохранён. Подпись приложения недоступна."});
     owner->OpenApplication(browser, frame, source, url, application, origin, identity, record);
    });
   });
  }];
 }

 void OfferApplication(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const std::string &address, bool gesture) {
  if (!browser || !frame) return;
  const auto source = frame->GetURL().ToString();
  if (!TAExternalProtocol::MayOffer(gesture, frame->IsMain(), IsCurrentProtocolSource(browser, frame, source),
                                   quitting || !mainNative, mainNative.attachedSheet != nil)) return;
  NSURL *url = [NSURL URLWithString:S(address)];
  if (!url) return;
  auto profile = ProfileFor(browser);
  const auto request = ++protocolRequest_, sequence = navigationSequence_;
  NSString *origin = AppLinkOrigin(source);
  NSString *scheme = url.scheme.lowercaseString;
  NSURL *application = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:url];
  NSDictionary *record = AppLinkRecord(profile, origin, scheme);
  NSString *path = ApplicationPath(application);
  if (![record[@"state"] isEqual:@"confirmed"] || !path.length ||
      ![path isEqual:record[@"application"]] || !NSApp.isActive) {
   ShowApplicationDialog(browser, frame, source, url, application, origin, record);
   return;
  }
  CefRefPtr<Client> owner(this);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
   NSString *identity = SignedApplicationIdentity(application);
   dispatch_async(dispatch_get_main_queue(), ^{
    if (owner->protocolRequest_ != request || owner->navigationSequence_ != sequence ||
        !NSApp.isActive || mainNative.attachedSheet || !owner->IsCurrentProtocolSource(browser, frame, source)) return;
    NSURL *current = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:url];
    NSDictionary *latest = AppLinkRecord(profile, origin, scheme);
    if (identity.length && [identity isEqual:record[@"codeHash"]] && [record isEqual:latest] &&
        [path isEqualToString:ApplicationPath(current)]) {
     owner->OpenApplication(browser, frame, source, url, application, origin);
    } else {
     owner->ShowApplicationDialog(browser, frame, source, url, current, origin, latest);
    }
   });
  });
 }
 public: explicit Client(std::string tab,std::string generation="",std::string initialURL="",bool popup=false,std::string opener="",bool transient=false,bool activate=true,std::string developerOwner=""):tab_(tab),generation_(generation),initialURL_(initialURL),opener_(opener),developerOwner_(developerOwner),popup_(popup),transient_(transient),activate_(activate){}
 void SetInitialNavigation(const std::string &navigation) { initialNavigation_=navigation; }
 void RestoreInitialNavigation(CefRefPtr<CefBrowser> browser) {
  if(initialNavigation_.empty())return;
  auto encoded=CefParseJSON(std::exchange(initialNavigation_,std::string()),JSON_PARSER_RFC);
  auto params=encoded&&encoded->GetType()==VTYPE_DICTIONARY?encoded->GetDictionary():nullptr;
  auto rows=params?params->GetList("entries"):nullptr;
  bool restored=false;
  if(rows&&rows->GetSize()>1) {
   auto host=browser->GetHost();
   host->ExecuteDevToolsMethod(0,"TAIGA.restoreNavigation",params);
   CefRefPtr<NavigationEntries> probe=new NavigationEntries(false);
   host->GetNavigationEntries(probe,true);
   restored=probe->total==static_cast<int>(rows->GetSize())&&probe->selected==params->GetInt("selected");
  }
  Send(@{@"event":@"navigation_restore",@"tab":S(tab_),@"restored":@(restored)});
  if(!restored)browser->GetMainFrame()->LoadURL(initialURL_);
 }
 bool GetPopupBinding(CefRefPtr<CefBrowser> browser,PopupBinding &binding) const {
  if(!popup_)return false;
  binding={tab_,generation_,ProfileFor(browser),initialURL_,opener_,transient_,activate_};return true;
 }
 CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
 void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser,CefRefPtr<CefFrame> frame,CefRefPtr<CefContextMenuParams> params,CefRefPtr<CefMenuModel> menu) override {
  if(!developerOwner_.empty())return;
  if(auto muted=desiredTabMuted.find(tab_);muted!=desiredTabMuted.end())browser->GetHost()->SetAudioMuted(muted->second);
  menu->AddSeparator();menu->AddItem(MENU_ID_USER_FIRST+102,EnglishUI()?"Inspect element":"Исследовать элемент");
  const auto link=params->GetLinkUrl().ToString();NSURL *address=[NSURL URLWithString:S(link)];
  if([address.scheme.lowercaseString isEqualToString:@"https"]||[address.scheme.lowercaseString isEqualToString:@"http"])
   menu->AddItem(MENU_ID_USER_FIRST+103,EnglishUI()?"Open link in incognito window":"Открыть ссылку в окне инкогнито");
  if(TAPrivacy::CleanLink(link, WebHost(link)))
   menu->AddItem(MENU_ID_USER_FIRST+104,EnglishUI()?"Copy clean link":"Скопировать ссылку без меток");
  if(!params->IsEditable())return;
  menu->AddSeparator();menu->AddItem(MENU_ID_USER_FIRST+101,EnglishUI()?"Edit text…":"Редактировать текст…");
 }
 bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser,CefRefPtr<CefFrame> frame,CefRefPtr<CefContextMenuParams> params,int command,EventFlags flags) override {
  if(command==MENU_ID_USER_FIRST+104){
   const auto link=params->GetLinkUrl().ToString();
   auto cleaned=TAPrivacy::CleanLink(link,WebHost(link));
   if(cleaned){
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:S(*cleaned) forType:NSPasteboardTypeString];
   }
   return true;
  }
  if(command==MENU_ID_USER_FIRST+102){TAEngineDeveloperTools(tab_.c_str(),1,params->GetXCoord(),params->GetYCoord());return true;}
  if(command==MENU_ID_USER_FIRST+103){Send(@{@"event":@"open_private_url",@"tab":S(tab_),@"url":S(params->GetLinkUrl().ToString())});return true;}
  if(command!=MENU_ID_USER_FIRST+101)return false;
  Send(@{@"event":@"text_editor",@"tab":S(tab_)});return true;
 }
 CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
 CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
 CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
 CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
 CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
 CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
 CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
 CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
 void OnFindResult(CefRefPtr<CefBrowser>,int,int count,const CefRect&,int ordinal,bool final) override { Send(@{@"event":@"find_result",@"tab":S(tab_),@"count":@(count),@"ordinal":@(ordinal),@"final":@(final)}); }
 CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
 void OnMediaAccessChange(CefRefPtr<CefBrowser>,bool video,bool audio) override { Send(@{@"event":@"capture",@"tab":S(tab_),@"active":@(video||audio)}); }
 void OnFullscreenModeChange(CefRefPtr<CefBrowser>,bool fullscreen) override {
  if(EngineFeature(@"embeddedPageFullscreen"))Send(@{@"event":@"page_fullscreen",@"tab":S(tab_),@"active":@(fullscreen)});
 }
 void OnGotFocus(CefRefPtr<CefBrowser>) override { Send(@{@"event":@"focus",@"tab":S(tab_)}); }
 bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,CefRefPtr<CefFrame> frame,CefProcessId source,CefRefPtr<CefProcessMessage> message) override {
  if(source!=PID_BROWSER||!message)return false;
  if(message->GetName()==CefString("TAIGA.SessionStorageIdentity")&&EngineFeature(@"sessionStorageRestore")) {
   CEF_REQUIRE_UI_THREAD();
   auto args=message->GetArgumentList();
   if(browser&&frame&&frame->IsMain()&&args&&args->GetSize()==2&&args->GetType(0)==VTYPE_STRING&&args->GetType(1)==VTYPE_STRING&&args->GetString(0).ToString()==generation_)
    BindStorageNamespace(browser,tab_,generation_,args->GetString(1).ToString());
   return true;
  }
  if(message->GetName()!=CefString("TAIGA.TabActivation")||!EngineFeature(@"nativeTabActivation"))return false;
  CEF_REQUIRE_UI_THREAD();
  auto it=tabs.find(tab_);
  if(!browser||!frame||!frame->IsMain()||it==tabs.end()||it->second.generation!=generation_||it->second.closeRequested||ProfileFor(browser).empty())return true;
  auto owned=it->second.view?it->second.view->GetBrowser():it->second.nativeBrowser;
  if(owned&&owned->IsSame(browser))Send(@{@"event":@"activation",@"tab":S(tab_)});
  return true;
 }
 bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser,CefRefPtr<CefFrame> frame,CefRefPtr<CefRequest> request,bool gesture,bool redirect) override {
  const auto address=request->GetURL().ToString();
  const bool main=frame->IsMain();
  if(main)++navigationSequence_;
  const auto destination=TAExternalProtocol::Classify(address);
  if(destination!=TAExternalProtocol::Destination::Browser){
   if(destination==TAExternalProtocol::Destination::Application)OfferApplication(browser,frame,address,gesture);
   return true;
  }
  const auto listed=ListedThreatHost(address);
  if(!listed.empty()){
   if(main){
    CancelProtocolDialog();
    auto previous=frame->GetURL().ToString();
    if(!ListedThreatHost(previous).empty())previous.clear();
    const uint64_t sequence=navigationSequence_;
    CefRefPtr<Client> client(this);
    dispatch_async(dispatch_get_main_queue(),^{
     if(client->navigationSequence_==sequence&&browser->IsValid())
      client->Send(@{@"event":@"threat_blocked",@"tab":S(client->tab_),@"host":S(listed),@"previousURL":S(previous)});
    });
   }
   return true;
  }
  if(main){
   CancelProtocolDialog();
   if(address.starts_with(YandexTLSOffer)&&request->GetMethod()=="GET") {
    auto result = address == initialURL_ ? std::exchange(yandexSearchResult_, {}) : std::string{};
    if(result.empty()) {
     // An opener-less result can retain only the search origin in the referrer.
     const auto referrer = request->GetReferrerURL();
     if(referrer=="https://yandex.ru/"||referrer=="https://ya.ru/"||IsYandexSearch(referrer)||
        (gesture&&IsYandexSearch(frame->GetURL()))) result = YandexSearchResult(address);
    }
    if(!result.empty()) {
     // Carry the search click through the existing tab. The new navigation
     // runs through the normal threat list and Chromium certificate checks.
     const auto sequence = navigationSequence_;
     CefRefPtr<Client> client(this);
     dispatch_async(dispatch_get_main_queue(), ^{
      if(quitting||client->navigationSequence_!=sequence||!browser->IsValid())return;
      auto mainFrame = browser->GetMainFrame();
      if(mainFrame&&mainFrame->IsValid()) mainFrame->LoadURL(result);
     });
     return true;
    }
   }
   if(tab_==selected)PrepareAudioOutputComponent(address);
   Send(@{@"event":@"navigation",@"tab":S(tab_),@"phase":@"request",@"url":S(address),@"redirect":@(redirect)});
  }
  return false;
 }
 bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser,const CefString&,bool reload,CefRefPtr<CefJSDialogCallback> callback) override {
  auto handle=tabs.find(tab_);
  const bool managed=handle!=tabs.end()&&handle->second.generation==generation_;
  if(managed&&handle->second.suspensionRequested){handle->second.closeRequested=false;handle->second.suspensionRequested=false;callback->Continue(false,CefString());Send(@{@"event":@"close_cancelled",@"tab":S(tab_)});return true;}
  NSAlert *alert=[[NSAlert alloc]init];unloadAlert_=alert;
  const std::string dialog=NSUUID.UUID.UUIDString.UTF8String;
  if(managed)handle->second.beforeUnload={dialog,alert,reload};
  alert.messageText=reload?DialogText(@"Перезагрузить страницу?"):DialogText(@"Покинуть страницу?");
  alert.informativeText=DialogText(@"Введённые данные могут не сохраниться.");alert.alertStyle=NSAlertStyleWarning;
  [alert addButtonWithTitle:reload?DialogText(@"Перезагрузить"):DialogText(@"Покинуть")];[alert addButtonWithTitle:DialogText(@"Остаться")];
  CefRefPtr<Client> keepAlive(this);
  [alert beginSheetModalForWindow:mainNative completionHandler:^(NSModalResponse response){
   if(keepAlive->unloadAlert_==alert)keepAlive->unloadAlert_=nil;
   auto it=tabs.find(keepAlive->tab_);
   const bool ownsHandle=it!=tabs.end()&&it->second.generation==keepAlive->generation_;
   if(ownsHandle&&it->second.beforeUnload.id==dialog)it->second.beforeUnload={};
   const bool accepted=response==NSAlertFirstButtonReturn;
   if(!accepted){
    const bool wasQuit=quitting;quitting=false;
    if(ownsHandle)it->second.closeRequested=false;
    auto frame=browser->IsValid()?browser->GetMainFrame():nullptr;
    keepAlive->Send(@{@"event":@"close_cancelled",@"applicationQuit":@(wasQuit),@"tab":S(keepAlive->tab_),
                      @"url":frame?S(frame->GetURL().ToString()):@""});
   }
   callback->Continue(accepted,CefString());
  }];return true;
 }
 void OnResetDialogState(CefRefPtr<CefBrowser>) override {
  CancelProtocolDialog();
  if(unloadAlert_){
   NSAlert *alert=unloadAlert_;unloadAlert_=nil;
   auto it=tabs.find(tab_);
   if(it!=tabs.end()&&it->second.generation==generation_&&it->second.beforeUnload.alert==alert)
    it->second.beforeUnload.responding=true;
   [mainNative endSheet:alert.window returnCode:NSAlertSecondButtonReturn];
  }
 }
 bool OnPreKeyEvent(CefRefPtr<CefBrowser>,const CefKeyEvent &event,CefEventHandle,bool *) override {
  if(!developerOwner_.empty())return false;
  // Space, Page Up/Down, Home/End and arrows can scroll with the pointer
  // outside the page. Identify the owning browser, not the mouse position.
  // Text editing must not start a backdrop capture stream.
  if(event.type==KEYEVENT_RAWKEYDOWN&&!event.focus_on_editable_field&&event.windows_key_code>=32&&event.windows_key_code<=40)
   Send(@{@"event":@"page_scroll_input",@"tab":S(tab_)});
  if(event.type!=KEYEVENT_RAWKEYDOWN||(!(event.modifiers&EVENTFLAG_COMMAND_DOWN)&&!(event.windows_key_code==9&&(event.modifiers&EVENTFLAG_CONTROL_DOWN))))return false;
  int modifiers=(event.modifiers&EVENTFLAG_COMMAND_DOWN)?1:0;
  if(event.modifiers&EVENTFLAG_SHIFT_DOWN)modifiers|=2;
  if(event.modifiers&EVENTFLAG_CONTROL_DOWN)modifiers|=4;
  if(event.modifiers&EVENTFLAG_ALT_DOWN)modifiers|=8;
  return TAHandleKey(event.windows_key_code,modifiers);
 }
 void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
  // The engine owns the DevTools frontend's internal request context. It is
  // not a website/profile and must not be rejected as an unrecognized page.
  // Only ShowDevTools creates this client with a known inspected owner.
  profile_=developerOwner_.empty()?ProfileFor(browser):developerOwner_;
  liveBrowsers[browser->GetIdentifier()]=browser;
  if(profile_.empty()) {
   dispatch_async(dispatch_get_main_queue(),^{browser->GetHost()->CloseBrowser(true);});
   return;
  }
  if(!developerOwner_.empty()){developerBrowsers.insert(browser->GetIdentifier());return;}
  Send(@{@"event":@"navigation",@"tab":S(tab_),@"phase":@"created",@"requestedURL":S(initialURL_)});
  if(tab_.rfind("external-",0)==0 || (popup_&&!tabs.count(tab_))) {
   const auto id=tab_,generation=generation_,profile=profile_,opener=opener_;const bool transient=transient_;
   // Default Chrome-created windows already own their WebContents. Recreating
   // their URL destroys chrome.tabs IDs and extension callbacks.
   dispatch_async(dispatch_get_main_queue(),^{AdoptExistingBrowser(browser,id,generation,profile,opener,transient);});
  }
  auto handle=tabs.find(tab_);
  if(handle!=tabs.end()&&handle->second.generation==generation_&&handle->second.closeRequested)
   dispatch_async(dispatch_get_main_queue(),^{browser->GetHost()->CloseBrowser(false);});
  // Observer installed lazily on first command.
  Send(@{@"event":@"created",@"tab":S(tab_),@"runtime":@(browser->GetHost()->GetRuntimeStyle())});
  const auto id=tab_,generation=generation_;
  dispatch_async(dispatch_get_main_queue(),^{CaptureStorageNamespace(browser,id,generation);});
 }
 void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
  CancelProtocolDialog();
  developerBrowsers.erase(browser->GetIdentifier());
  liveBrowsers.erase(browser->GetIdentifier());
  auto it=tabs.find(tab_);if(it!=tabs.end()&&it->second.generation==generation_){desiredTabMuted.erase(tab_);tabs.erase(it);}
  Send(@{@"event":@"closed",@"tab":S(tab_)});
  if(quitting&&liveBrowsers.empty()&&!loopEnding){loopEnding=true;readyContexts.clear();contexts.clear();CefQuitMessageLoop();}
 }
 bool OnBeforePopup(CefRefPtr<CefBrowser> browser,CefRefPtr<CefFrame> frame,int,const CefString &url,const CefString&,WindowOpenDisposition disposition,bool gesture,const CefPopupFeatures&,CefWindowInfo&,CefRefPtr<CefClient>&client,CefBrowserSettings&,CefRefPtr<CefDictionaryValue>&,bool*) override {
  auto parent=tabs.find(tab_);
  if(quitting||disposition==CEF_WOD_OFF_THE_RECORD||(parent!=tabs.end()&&parent->second.closeRequested))return true;
  const auto address = url.ToString();
  const auto destination=TAExternalProtocol::Classify(address);
  if(destination!=TAExternalProtocol::Destination::Browser){
   if(destination==TAExternalProtocol::Destination::Application)OfferApplication(browser,frame,address,gesture);
   return true;
  }
  std::string id=NSUUID.UUID.UUIDString.UTF8String,generation=NSUUID.UUID.UUIDString.UTF8String;
  CefRefPtr<Client> popup = new Client(id,generation,address,true,tab_,disposition==CEF_WOD_NEW_POPUP,disposition!=CEF_WOD_NEW_BACKGROUND_TAB);
  if(gesture&&frame&&frame->IsMain()&&address.starts_with(YandexTLSOffer)&&IsYandexSearch(frame->GetURL()))
   popup->yandexSearchResult_ = YandexSearchResult(address);
  client = popup;
  return false;
 }
 void OnAddressChange(CefRefPtr<CefBrowser> browser,CefRefPtr<CefFrame> frame,const CefString &url) override {
  if(frame->IsMain()&&protocolAlert_&&url.ToString()!=protocolSource_)CancelProtocolDialog();
  if(frame->IsMain()) Send(@{@"event":@"url",@"tab":S(tab_),@"value":S(url.ToString())});
 }
 void OnFaviconURLChange(CefRefPtr<CefBrowser> browser,const std::vector<CefString>&urls) override {
  const auto page=browser->GetMainFrame()->GetURL().ToString();
  if(urls.empty()){Send(@{@"event":@"favicon",@"tab":S(tab_),@"pageURL":S(page),@"data":@""});return;}
  browser->GetHost()->DownloadImage(urls.front(),true,32,false,new FaviconResult(tab_,generation_,page));
 }
 void OnTitleChange(CefRefPtr<CefBrowser>,const CefString &title) override { Send(@{@"event":@"title",@"tab":S(tab_),@"value":S(title.ToString())}); }
 void OnLoadingStateChange(CefRefPtr<CefBrowser> browser,bool loading,bool back,bool forward) override {
  if(!loading&&!controlReadySent_&&!profile_.empty()&&tab_=="control-"+profile_) {
   controlReadySent_=true;
   // Protected preference validation can finish after browser creation. Prepare
   // the actual profile once its private control document is loaded, before
   // Swift inspects installed packages or releases restored website tabs.
   PrepareExtensionPreferences(browser->GetHost()->GetRequestContext());
   Send(@{@"event":@"control_ready",@"tab":S(tab_)});
  }
  Send(@{@"event":@"loading",@"tab":S(tab_),@"loading":@(loading),@"back":@(back),@"forward":@(forward)});
 }
 void OnLoadStart(CefRefPtr<CefBrowser>,CefRefPtr<CefFrame> frame,TransitionType) override {
  if(frame->IsMain())Send(@{@"event":@"navigation",@"tab":S(tab_),@"phase":@"document"});
 }
 void OnLoadEnd(CefRefPtr<CefBrowser>,CefRefPtr<CefFrame> frame,int status) override {
  if(!developerOwner_.empty()){ApplyDeveloperTheme(frame);return;}
  if(frame->IsMain())Send(@{@"event":@"navigation",@"tab":S(tab_),@"phase":@"committed",@"url":S(frame->GetURL().ToString()),@"httpStatus":@(status)});
 }
 bool CanDownload(CefRefPtr<CefBrowser>,const CefString &url,const CefString &) override {
  const auto listed=ListedThreatHost(url.ToString());
  if(listed.empty())return true;
  ReportBlockedDownload(profile_,listed);
  return false;
 }
 bool OnBeforeDownload(CefRefPtr<CefBrowser> browser,CefRefPtr<CefDownloadItem> item,const CefString &name,CefRefPtr<CefBeforeDownloadCallback> callback) override {
  auto listed=ListedThreatHost(item->GetURL().ToString());
  if(listed.empty())listed=ListedThreatHost(item->GetOriginalUrl().ToString());
  if(!listed.empty()) {
   ReportBlockedDownload(profile_,listed);
   // Taking ownership and dropping the callback cancels before file selection.
   return true;
  }
  downloadNames[{profile_,item->GetId()}]=name.ToString();
  Send(@{@"event":@"download_started",@"tab":S(tab_),@"sourceURL":S(item->GetOriginalUrl().ToString()),@"committedURL":S(browser->GetMainFrame()->GetURL().ToString())});
  // Chrome-style handling honours the profile's download folder, Save As
  // preference and collision-safe filename reservation. Updates still reach us.
  return false;
 }
 void OnDownloadUpdated(CefRefPtr<CefBrowser> browser,CefRefPtr<CefDownloadItem> item,CefRefPtr<CefDownloadItemCallback> callback) override {
  auto owner=profile_;auto key=std::make_pair(owner,item->GetId());
  if(browser&&browser->GetMainFrame())Send(@{@"event":@"download_started",@"tab":S(tab_),@"sourceURL":S(item->GetOriginalUrl().ToString()),@"committedURL":S(browser->GetMainFrame()->GetURL().ToString())});
  NSString *path=S(item->GetFullPath().ToString());
  const bool complete=item->IsComplete(), interrupted=item->IsInterrupted();
  const bool inProgress=item->IsInProgress(), resumable=interrupted&&CanResumeInterruptedDownload(item);
  NSString *name=complete?path.lastPathComponent:S(downloadNames[key]);
  if(!name.length)name=S(item->GetSuggestedFileName().ToString());
  if(!name.length) {
   name=path.lastPathComponent;
   if(!complete&&[name.pathExtension isEqualToString:@"crdownload"])
    name=[name hasPrefix:@".taiga-"]?nil:name.stringByDeletingPathExtension;
  }
  if(!name.length)name=@"Файл";
  if(inProgress||resumable)activeDownloads[key]=callback;else activeDownloads.erase(key);
  NSMutableDictionary *event=[@{@"event":@"download",@"tab":S(tab_),@"profile":S(owner),@"id":@(item->GetId()),@"path":path,@"name":name,@"percent":@(item->GetPercentComplete()),@"complete":@(complete),@"cancelled":@(item->IsCanceled()),@"interrupted":@(interrupted),@"resumable":@(resumable),@"paused":@(inProgress&&item->IsPaused())} mutableCopy];
  event[@"receivedBytes"]=@(item->GetReceivedBytes());event[@"totalBytes"]=@(item->GetTotalBytes());
  NSURLComponents *downloadSource=[NSURLComponents componentsWithString:S(item->GetOriginalUrl().ToString())];
  if(([[downloadSource.scheme lowercaseString] isEqualToString:@"http"]||[[downloadSource.scheme lowercaseString] isEqualToString:@"https"])&&downloadSource.host.length)
   event[@"sourceHost"]=[downloadSource.host lowercaseString];
  if(EngineFeature(@"nativeDetachedDownloads")&&browser&&browser->GetHost()->GetClient().get()==this)event[@"knownOrigin"]=@YES;
  if(EngineFeature(@"resumableShutdown")) {
   // The engine's in-progress database serializes timestamps in milliseconds.
   event[@"nativeStart"]=[@(item->GetStartTime().val/1000) stringValue];
   if(resumable&&item->GetInterruptReason()==CEF_DOWNLOAD_INTERRUPT_REASON_USER_SHUTDOWN)event[@"shutdownPaused"]=@YES;
  }
  Send(event);
  if(!inProgress&&!resumable)downloadNames.erase(key);
 }
 void OnLoadError(CefRefPtr<CefBrowser>,CefRefPtr<CefFrame> frame,ErrorCode code,const CefString &text,const CefString &failedURL) override {
  if(frame->IsMain())Send(@{@"event":@"navigation",@"tab":S(tab_),@"phase":@"failed",@"url":S(failedURL.ToString()),@"code":@(code),@"message":S(text.ToString())});
  if(frame->IsMain() && code!=ERR_ABORTED) Send(@{@"event":@"error",@"tab":S(tab_),@"value":S(text.ToString())});
 }
 IMPLEMENT_REFCOUNTING(Client);
};
class BrowserDelegate:public CefBrowserViewDelegate {
 public: cef_runtime_style_t GetBrowserRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
 bool OnPopupBrowserViewCreated(CefRefPtr<CefBrowserView>,CefRefPtr<CefBrowserView>,bool) override;
 IMPLEMENT_REFCOUNTING(BrowserDelegate);
};
static void ConfigureEmbeddedWindow(NSWindow *native) {
 native.titleVisibility=NSWindowTitleHidden;
 native.titlebarAppearsTransparent=YES;
 native.hasShadow=NO;
 native.styleMask=NSWindowStyleMaskBorderless;
 native.movable=NO;
 // CEF can detach a hidden child. When Show orders it back into the fullscreen
 // Space, AppKit must not start a separate transition on its borderless frame.
 auto behavior=native.collectionBehavior;
 behavior &= ~(NSWindowCollectionBehaviorPrimary | NSWindowCollectionBehaviorFullScreenPrimary |
               NSWindowCollectionBehaviorFullScreenNone);
 native.collectionBehavior=behavior | NSWindowCollectionBehaviorFullScreenAuxiliary;
 [mainNative addChildWindow:native ordered:NSWindowAbove];
}
class WindowDelegate:public CefWindowDelegate {
 std::string tab_;
 public:explicit WindowDelegate(std::string tab):tab_(tab){}
 void OnWindowCreated(CefRefPtr<CefWindow> window) override {
  auto it=tabs.find(tab_);if(it==tabs.end())return;
  const auto generation=it->second.generation;
  NSView *handle=(__bridge NSView*)window->GetWindowHandle();NSWindow *native=handle.window;
  native.identifier=[EmbeddedSurfaceIdentifierPrefix stringByAppendingString:S(tab_)];
  if(EmbeddedSurfacesHidden()&&EngineFeature(@"initiallyHiddenEmbeddedPages")){
   // Hide the native ancestor while retaining the browser view's layout.
   handle.hidden=YES;
   it->second.awaitingFirstShow=true;
  }
  it->second.window=window;window->AddChildView(it->second.view);window->SetToFillLayout();
  ConfigureEmbeddedWindow(native);
  if(it->second.closeRequested){window->Hide();if(auto browser=it->second.view->GetBrowser())browser->GetHost()->CloseBrowser(false);}
  else if(tab_==selected&&!EmbeddedSurfacesHidden())window->Show();else window->Hide();
  if(!it->second.closeRequested) {
   if(auto browser=it->second.view->GetBrowser()) {
    auto client=browser->GetHost()->GetClient();
    if(auto ownClient=dynamic_cast<Client*>(client.get()))ownClient->RestoreInitialNavigation(browser);
   }
  }
  Emit(@{@"event":@"window",@"tab":S(tab_),@"generation":S(generation)});
 }
 bool IsFrameless(CefRefPtr<CefWindow>) override { return true; }
 bool WithStandardWindowButtons(CefRefPtr<CefWindow>) override { return false; }
 bool GetTitlebarHeight(CefRefPtr<CefWindow>,float *height) override { *height=0;return true; }
 CefRect GetInitialBounds(CefRefPtr<CefWindow>) override { return CefRect(120,240,1200,650); }
 cef_runtime_style_t GetWindowRuntimeStyle() override {return CEF_RUNTIME_STYLE_CHROME;}
 bool CanClose(CefRefPtr<CefWindow> window) override { auto it=tabs.find(tab_);if(it==tabs.end())return true;auto b=it->second.view->GetBrowser();return !b||b->GetHost()->TryCloseBrowser(); }
 IMPLEMENT_REFCOUNTING(WindowDelegate);
};
class DeveloperWindowDelegate: public CefWindowDelegate {
 CefRefPtr<CefBrowserView> view_;
 public:
 explicit DeveloperWindowDelegate(CefRefPtr<CefBrowserView> view):view_(view){}
 void OnWindowCreated(CefRefPtr<CefWindow> window) override {
  window->SetTitle(EnglishUI()?"Developer Tools · TAIGA":"Инструменты разработчика · TAIGA");
  window->SetToFillLayout();window->AddChildView(view_);
  NSView *handle=(__bridge NSView*)window->GetWindowHandle();
  handle.window.identifier=@"taiga.developer-tools";
  StyleInspectorWindow(handle.window);
  if(NSScreen *screen=mainNative.screen) {
   NSRect visible=screen.visibleFrame;
   CGFloat w=MIN(1100,visible.size.width-32),h=MIN(760,visible.size.height-32);
   [handle.window setFrame:NSMakeRect(round(NSMidX(visible)-w/2),round(NSMidY(visible)-h/2),w,h) display:NO];
  }
  window->Show();view_->RequestFocus();
 }
 void OnWindowDestroyed(CefRefPtr<CefWindow>) override {view_=nullptr;}
 CefRect GetInitialBounds(CefRefPtr<CefWindow>) override {return CefRect(140,140,1100,760);}
 CefSize GetMinimumSize(CefRefPtr<CefView>) override {return CefSize(640,420);}
 bool CanClose(CefRefPtr<CefWindow>) override {
  auto browser=view_?view_->GetBrowser():nullptr;
  return !browser||browser->GetHost()->TryCloseBrowser();
 }
 cef_runtime_style_t GetWindowRuntimeStyle() override {return CEF_RUNTIME_STYLE_CHROME;}
 IMPLEMENT_REFCOUNTING(DeveloperWindowDelegate);
};
bool BrowserDelegate::OnPopupBrowserViewCreated(CefRefPtr<CefBrowserView>,CefRefPtr<CefBrowserView> view,bool devtools) {
 if(devtools){CefWindow::CreateTopLevelWindow(new DeveloperWindowDelegate(view));return true;}
 auto browser=view->GetBrowser();if(!browser)return false;
 // CEF Chrome style calls this before OnAfterCreated (unlike the public
 // header's documented order). Read immutable popup identity from the client
 // assigned in OnBeforePopup, which is already available at this point.
 auto client=browser->GetHost()->GetClient();
 auto ownClient=dynamic_cast<Client*>(client.get());PopupBinding popup;
 if(!ownClient||!ownClient->GetPopupBinding(browser,popup))return false;
 tabs[popup.id]={view,nullptr,nullptr,popup.generation,false};
 Emit(@{@"event":@"adopted",@"tab":S(popup.id),@"generation":S(popup.generation),@"profile":S(popup.profile),@"url":S(popup.url),@"opener":S(popup.opener),@"transient":@(popup.transient),@"activate":@(popup.activate)});
 CefWindow::CreateTopLevelWindow(new WindowDelegate(popup.id));
 return true;
}
static void AdoptExistingBrowser(CefRefPtr<CefBrowser> browser,std::string id,std::string generation,std::string profile,std::string opener,bool transient) {
 if(tabs.count(id)||!liveBrowsers.count(browser->GetIdentifier()))return;
 auto view=CefBrowserView::GetForBrowser(browser);
 auto window=view?view->GetWindow():nullptr;
 NSView *handle=(__bridge NSView*)browser->GetHost()->GetWindowHandle();
 NSWindow *native=handle.window;const bool activate=native.isKeyWindow;
 const bool embedded=!view&&EngineFeature(@"nativeExtensionWindows");
 tabs[id]={view,nullptr,window,generation,false,view?nullptr:browser,false,embedded};
 if((window||embedded)&&native)ConfigureEmbeddedWindow(native);
 if(EmbeddedSurfacesHidden()){
  if(window)window->Hide();
  else if(embedded)[native orderOut:nil];
 }
 NSString *url=S(browser->GetMainFrame()->GetURL().ToString());
 NSMutableDictionary *event=[@{@"event":@"adopted",@"tab":S(id),@"generation":S(generation),@"profile":S(profile),@"url":url,@"transient":@(transient),@"activate":@(activate),@"standalone":@(!view&&!embedded)} mutableCopy];
 if(!opener.empty())event[@"opener"]=S(opener);
 Emit(event);
 if(quitting)browser->GetHost()->CloseBrowser(false);
}
class App:public CefApp,public CefBrowserProcessHandler,public CefResourceBundleHandler {
 public: CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
 void OnRegisterCustomPreferences(cef_preferences_type_t type,CefRawPtr<CefPreferenceRegistrar> registrar) override {
  if (type != CEF_PREFERENCES_TYPE_REQUEST_CONTEXT) return;
  // Only install this additional root in engines enforcing the DNS scope.
  if (EngineFeature(@"sitePrivacy")) RegisterNationalTLSRoot(registrar);
  if(EngineFeature(@"sessionStorageRestore")) {
   auto value=CefValue::Create();value->SetDictionary(CefDictionaryValue::Create());
   registrar->AddPreference(SessionStoragePreference,value);
  }
 }
 CefRefPtr<CefResourceBundleHandler> GetResourceBundleHandler() override { return this; }
 bool GetLocalizedString(int stringID,CefString &value) override {
  static NSDictionary *strings;static dispatch_once_t once;
  dispatch_once(&once,^{NSData *data=[NSData dataWithContentsOfFile:[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:EnglishUI()?@"branding-en.json":@"branding-ru.json"]];id object=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;strings=[object isKindOfClass:NSDictionary.class]?object:@{};});
  NSString *text=strings[[@(stringID) stringValue]];if(![text isKindOfClass:NSString.class])return false;
  value=text.UTF8String;return true;
 }
 bool GetDataResource(int resourceID,void *&data,size_t &size) override {
  // The pinned GRIT extensions resource range. Build-time checks verify both
  // entries against the SDK before shipping any replacement.
  constexpr int managerHTML = 18700, managerScript = 18701;
  // These IDs and the module templates are checked against the pinned SDK
  // by devtools_resources.py. The payload must outlive the resource request.
  constexpr int toolsI18n=52477, toolsSettings=53018, toolsTheme=53016;
  if(resourceID==toolsI18n||resourceID==toolsSettings||resourceID==toolsTheme) {
   static NSData *localeModule,*settingsModule,*themeModule;
   static dispatch_once_t toolsOnce;
   dispatch_once(&toolsOnce,^{
    NSString *dir=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"DevTools"];
    NSString *source=[NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"i18n.js"]
                                              encoding:NSUTF8StringEncoding error:nil];
    localeModule=[[source stringByReplacingOccurrencesOfString:@"__TAIGA_LOCALE__"
                         withString:EnglishUI()?@"en-US":@"ru"] dataUsingEncoding:NSUTF8StringEncoding];
    settingsModule=[NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"settings.js"]];
    themeModule=[NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"theme.js"]];
   });
   NSData *module=resourceID==toolsI18n?localeModule:resourceID==toolsTheme?themeModule:settingsModule;
   if(!module.length)return false;
   data=const_cast<void *>(module.bytes);size=module.length;
   return true;
  }
  if(resourceID != managerHTML && resourceID != managerScript) return false;
  static NSData *html, *script;
  static dispatch_once_t once;
  dispatch_once(&once,^{
   NSString *directory = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"ExtensionManager"];
   html = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:EnglishUI()?@"extensions-en.html":@"extensions.html"]];
   script = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:@"extensions.js"]];
  });
  NSData *resource = resourceID == managerHTML ? html : script;
  if(!resource.length) return false;
  data = const_cast<void *>(resource.bytes);
  size = resource.length;
  return true;
 }
 bool GetDataResourceForScale(int,ScaleFactor,void *&,size_t &) override { return false; }
 CefRefPtr<CefClient> GetDefaultClient() override { return new Client("external-"+std::string(NSUUID.UUID.UUIDString.UTF8String),NSUUID.UUID.UUIDString.UTF8String); }
 void OnContextInitialized() override {
  NSRect initialFrame=NSMakeRect(120,130,1360,860);
  // Place isolated QA windows on the laptop before AppKit first orders them.
  if(IsIsolatedMaintenanceLaunch()) {
   for(NSScreen *screen in NSScreen.screens) {
    CGDirectDisplayID display=[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    if(!CGDisplayIsBuiltin(display))continue;
    NSRect area=screen.visibleFrame;
    CGFloat width=std::min<CGFloat>(1200,NSWidth(area)-40),height=std::min<CGFloat>(760,NSHeight(area)-40);
    initialFrame=NSMakeRect(floor(NSMidX(area)-width/2),floor(NSMidY(area)-height/2),width,height);
    break;
   }
  }
  mainNative=[[NSWindow alloc]initWithContentRect:initialFrame styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable|NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
  mainNative.title=[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"]?:@"TAIGA";mainNative.titleVisibility=NSWindowTitleHidden;mainNative.titlebarAppearsTransparent=YES;mainNative.minSize=NSMakeSize(760,540);
  if(IsIsolatedMaintenanceLaunch()) {
   [mainNative setFrame:initialFrame display:NO];
  } else {
   [mainNative setFrameUsingName:@"TAIGA Main Window"];
   [mainNative setFrameAutosaveName:@"TAIGA Main Window"];
  }
  const bool agentMCP=[NSBundle.mainBundle.bundleIdentifier isEqualToString:@"app.taiga.browser.agent"]&&
      [NSProcessInfo.processInfo.arguments containsObject:@"--taiga-agent-mcp"];
  TAInstall((__bridge void*)mainNative);
  if(!agentMCP&&!NSApp.isHidden)[mainNative makeKeyAndOrderFront:nil];
  nativeReady=true;OpenCommandLineURLs(CefCommandLine::GetGlobalCommandLine(),CefString());
 }
 bool OnAlreadyRunningAppRelaunch(CefRefPtr<CefCommandLine> command,const CefString &directory) override {
  OpenCommandLineURLs(command,directory);if(nativeReady)Emit(@{@"event":@"reopen_window"});return true;
 }
 void OnBeforeCommandLineProcessing(const CefString &process,CefRefPtr<CefCommandLine> cmd) override {
  if(process.empty()) {
   // Private pages follow Chromium's native theme directly. AppKit owns TAIGA's theme.
   cmd->AppendSwitchWithValue("lang",EnglishUI()?"en-US":"ru");
   cmd->RemoveSwitch("force-dark-mode");
   cmd->AppendSwitch("force-light-mode");
   if(IsPrivateSession()) { cmd->AppendSwitch("disable-extensions");cmd->AppendSwitchWithValue("password-store","basic"); }
   if(EngineFeature(@"nativeExtensionWindows"))cmd->AppendSwitch("taiga-native-browser-chrome");
   if(EngineFeature(@"nativeExtensionNetwork"))cmd->AppendSwitch("taiga-extension-network");
   cmd->AppendSwitch("taiga-browser-control");cmd->AppendSwitch("enable-crx-hash-check");cmd->AppendSwitch("disable-background-networking");cmd->AppendSwitch("disable-component-update");cmd->AppendSwitch("disable-sync");cmd->AppendSwitch("no-first-run");
   if(EngineFeature(@"googleServicePrivacy")) {
    cmd->AppendSwitch("taiga-google-privacy");
    cmd->AppendSwitch("disable-domain-reliability");
    auto blink=cmd->GetSwitchValue("disable-blink-features").ToString();
    if(!blink.empty())blink+=',';
    cmd->AppendSwitchWithValue("disable-blink-features",blink+
       "AdInterestGroupAPI,AttributionReporting,Fledge,PushMessaging,SharedStorageAPI,TopicsAPI");
   }
   if(EngineFeature(@"flatEmbeddedSurfaces"))cmd->AppendSwitch("taiga-square-embedded-surfaces");
   if(EngineFeature(@"smallBackdropCapture"))cmd->AppendSwitch("taiga-small-backdrop");
   if(EngineFeature(@"nativeDetachedDownloads"))cmd->AppendSwitch("taiga-detached-downloads");
   if(EngineFeature(@"resumableShutdown"))cmd->AppendSwitch("taiga-resumable-shutdown");
   if(EngineFeature(@"nativeSessionRestore"))cmd->AppendSwitch("taiga-native-session");
   if(EngineFeature(@"portableNavigation"))cmd->AppendSwitch("taiga-portable-navigation");
   if(EngineFeature(@"sessionStorageRestore"))cmd->AppendSwitch("taiga-session-storage-restore");
   if(EngineFeature(@"retainedTabDiscard")){
    cmd->AppendSwitch("taiga-retained-discard");
    if(EngineFeature(@"singleEntryRetainedDiscard")&&EngineFeature(@"allFrameMemoryInspection")){
     cmd->AppendSwitch("taiga-memory-frames");
     if(EngineFeature(@"dynamicFrameFreeze")&&EngineFeature(@"lifecycleHandlerFreeze"))cmd->AppendSwitch("taiga-dynamic-frame-freeze");
    }
    auto features=cmd->GetSwitchValue("enable-features").ToString();
    cmd->AppendSwitchWithValue("enable-features",features.empty()?"WebContentsDiscard":features+",WebContentsDiscard");
   }
   if(EngineFeature(@"siteZoomImport"))cmd->AppendSwitch("taiga-site-zoom-import");
   if(EngineFeature(@"embeddedPageFullscreen"))cmd->AppendSwitch("taiga-embedded-page-fullscreen");
   if(EngineFeature(@"initiallyHiddenEmbeddedPages"))cmd->AppendSwitch("taiga-initially-hidden-embedded-pages");
   // Release hidden native windows' frame buffers and recreate them on demand.
   auto enabled=cmd->GetSwitchValue("enable-features").ToString();
   std::string eviction="NotifyCompositorOfWindowVisibilityOnMacOs,VizBufferQueueDiscardOnVisibilityChange";
   const bool hiddenWindowSurfaceEviction=EngineFeature(@"hiddenWindowSurfaceEviction");
   if(hiddenWindowSurfaceEviction)eviction+=",HideDelegatedFrameHostMac";
   if(EngineFeature(@"sitePrivacy"))
    eviction+=",GlobalPrivacyControlForce,LocalNetworkAccessChecks,LocalNetworkAccessChecksWebRTC,LocalNetworkAccessChecksWebSockets,LocalNetworkAccessChecksWebTransport,ReduceAcceptLanguage";
   if(EngineFeature(@"googleServicePrivacy"))
    eviction+=",LocationProviderManager:LocationProviderManagerMode/PlatformOnly";
   cmd->AppendSwitchWithValue("enable-features",enabled.empty()?eviction:enabled+","+eviction);
   auto features=cmd->GetSwitchValue("disable-features").ToString();
   // Cap the saved-frame cache and keep a single GPU-composited output per
   // window. Per-tile Core Animation overlays retain imports after hiding.
   if(hiddenWindowSurfaceEviction){
    if(!features.empty())features+=',';
    features+="ScalableFrameEviction,CoreAnimationRenderer";
   }
   // Chromium otherwise probes Google's AI Mode eligibility on first startup.
   if(EngineFeature(@"googleServicePrivacy")){
    if(!features.empty())features+=',';
    features+="AimEnabled,AimServerEligibilityEnabled";
   }
   // Use the system clock for certificate checks without querying the browser's time service.
   cmd->AppendSwitchWithValue("disable-features",features+",WebContentsForceDark,MediaRouter,OptimizationHints,AutofillServerCommunication,NetworkTimeServiceQuerying");
   if(IsPrivateSession()||(EngineFeature(@"browserProtocolControl")&&EngineFeature(@"persistentExtensions")))return;
   NSString *support=SupportDirectory();
   NSData *data=[NSData dataWithContentsOfFile:[support stringByAppendingPathComponent:@"extensions.json"]];
   id stored=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
   NSMutableArray *paths=[stored isKindOfClass:NSArray.class]?[stored mutableCopy]:[NSMutableArray array];
   NSString *videoExtension=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"VOT"];
   if([[NSFileManager defaultManager] fileExistsAtPath:[videoExtension stringByAppendingPathComponent:@"manifest.json"]])[paths addObject:videoExtension];
   if([paths isKindOfClass:NSArray.class]&&paths.count)cmd->AppendSwitchWithValue("load-extension",[[paths componentsJoinedByString:@","] UTF8String]);
  }
 }
 IMPLEMENT_REFCOUNTING(App);
};
static CefRefPtr<CefBrowser> Browser(const char *id) { auto it=tabs.find(id); return it==tabs.end()?nullptr:it->second.nativeBrowser?it->second.nativeBrowser:it->second.view?it->second.view->GetBrowser():nullptr; }
static void CreateView(const std::string &id,const std::string &profile,const std::string &url,const std::string &generation,const std::string &navigation) {
 if(quitting||!mainNative)return;
 CefRefPtr<Client> client=new Client(id,generation,url);client->SetInitialNavigation(navigation);
 auto extra=EngineFeature(@"sessionStorageRestore")?CefDictionaryValue::Create():nullptr;
 if(extra)extra->SetString("taigaTabId",id);
 CefBrowserSettings settings; auto view=CefBrowserView::CreateBrowserView(client,navigation.empty()?url:std::string(),settings,extra,contexts[profile],new BrowserDelegate());
 if(!view) { Emit(@{@"event":@"error",@"tab":S(id),@"generation":S(generation),@"creationFailed":@YES,@"value":@"Chromium view creation failed"});return; }
 tabs[id]={view,nullptr,nullptr,generation,false};CefWindow::CreateTopLevelWindow(new WindowDelegate(id));
}
static bool SetSearchProvider(CefRefPtr<CefRequestContext> context,int provider) {
 if(provider<0||provider>2)return false;
 const char *names[]={"Яндекс","Google","DuckDuckGo"};
 const char *keywords[]={"yandex.ru","google.com","duckduckgo.com"};
 const char *urls[]={"https://yandex.ru/search/?text={searchTerms}","https://www.google.com/search?q={searchTerms}","https://duckduckgo.com/?q={searchTerms}"};
 auto data=CefDictionaryValue::Create();data->SetString("short_name",names[provider]);
 data->SetString("keyword",keywords[provider]);data->SetString("url",urls[provider]);
 auto encodings=CefListValue::Create();encodings->SetString(0,"UTF-8");data->SetList("input_encodings",encodings);
 auto value=CefValue::Create();value->SetDictionary(data);CefString error;
 return context->SetPreference("default_search_provider_data.template_url_data",value,error);
}
void TAEngineSetSearchProvider(const char *profile,int provider) {
 if(!profile||provider<0||provider>2)return;
 desiredSearchProviders[profile]=provider;
 auto current=contexts.find(profile);
 if(current!=contexts.end()&&readyContexts.contains(profile))SetSearchProvider(current->second,provider);
}
char *TAEngineCopySearchTemplate(const char *profile) {
 if(!profile)return nullptr;auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return nullptr;
 auto value=found->second->GetPreference("default_search_provider_data.template_url_data");
 auto data=value&&value->GetType()==VTYPE_DICTIONARY?value->GetDictionary():nullptr;
 if(!data||data->GetType("url")!=VTYPE_STRING)return nullptr;
 return strdup(data->GetString("url").ToString().c_str());
}
char *TAEngineCopyDownloadPreferences(const char *profile) {
 if(!profile)return nullptr;auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return nullptr;
 auto context=found->second;auto directory=context->GetPreference("download.default_directory");
 auto prompt=context->GetPreference("download.prompt_for_download");
 if(!directory||directory->GetType()!=VTYPE_STRING||!prompt||prompt->GetType()!=VTYPE_BOOL)return nullptr;
 auto data=CefDictionaryValue::Create();data->SetValue("directory",directory);data->SetValue("askWhereToSave",prompt);
 data->SetBool("canChangeDirectory",context->CanSetPreference("download.default_directory"));
 data->SetBool("canChangePrompt",context->CanSetPreference("download.prompt_for_download"));
 auto value=CefValue::Create();value->SetDictionary(data);
 return strdup(CefWriteJSON(value,JSON_WRITER_DEFAULT).ToString().c_str());
}
char *TAEngineUpdateDownloadPreferences(const char *profile,const char *json) {
 auto failure=[](const std::string &message)->char* {auto object=CefDictionaryValue::Create();object->SetString("error",message);auto value=CefValue::Create();value->SetDictionary(object);return strdup(CefWriteJSON(value,JSON_WRITER_DEFAULT).ToString().c_str());};
 if(!profile||!json)return failure("Настройки загрузок недоступны");
 auto found=contexts.find(profile);if(found==contexts.end()||!readyContexts.contains(profile))return failure("Дождись запуска профиля");
 auto parsed=CefParseJSON(json,JSON_PARSER_RFC);
 if(!parsed||parsed->GetType()!=VTYPE_DICTIONARY)return failure("Неверные параметры загрузок");
 auto patch=parsed->GetDictionary();CefDictionaryValue::KeyList keys;patch->GetKeys(keys);
 if(keys.empty())return TAEngineCopyDownloadPreferences(profile);
 std::vector<std::pair<std::string,CefRefPtr<CefValue>>> changes,previous;
 for(const auto &key:keys){
  const auto name=key.ToString();const bool folder=name=="directory",prompt=name=="askWhereToSave";
  if((!folder&&!prompt)||(folder&&patch->GetType(key)!=VTYPE_STRING)||(prompt&&patch->GetType(key)!=VTYPE_BOOL))return failure("Неизвестный параметр загрузок");
  const std::string preference=folder?"download.default_directory":"download.prompt_for_download";
  if(!found->second->CanSetPreference(preference))return failure("Параметром управляет политика или расширение");
  changes.emplace_back(preference,patch->GetValue(key));previous.emplace_back(preference,found->second->GetPreference(preference));
 }
 for(size_t index=0;index<changes.size();++index){CefString error;
  if(!found->second->SetPreference(changes[index].first,changes[index].second,error)){
   bool restored=true;for(size_t before=0;before<index;++before){CefString rollback;restored=found->second->SetPreference(previous[before].first,previous[before].second,rollback)&&restored;}
   return failure(restored?"Не удалось изменить настройки загрузок":"Часть параметров изменилась. Обнови настройки.");
  }
 }
 if(patch->HasKey("directory")&&found->second->CanSetPreference("download.directory_upgrade")){auto upgraded=CefValue::Create();upgraded->SetBool(true);CefString error;found->second->SetPreference("download.directory_upgrade",upgraded,error);}
 return TAEngineCopyDownloadPreferences(profile);
}
char *TAEngineCopyPagePreferences(const char *profile) {
 if(!profile)return nullptr;auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return nullptr;
 auto selected=found->second->GetPreference("intl.selected_languages"),effective=found->second->GetPreference("intl.accept_languages");
 auto pdf=found->second->GetPreference("plugins.always_open_pdf_externally");
 if(!selected||selected->GetType()!=VTYPE_STRING||!effective||effective->GetType()!=VTYPE_STRING||!pdf||pdf->GetType()!=VTYPE_BOOL)return nullptr;
 auto split=[](const std::string &text){auto list=CefListValue::Create();size_t start=0;while(start<text.size()){size_t end=text.find(',',start);if(end==std::string::npos)end=text.size();if(end>start)list->SetString(list->GetSize(),text.substr(start,end-start));start=end+1;}return list;};
 auto selectedText=selected->GetString().ToString();if(selectedText.empty())selectedText=effective->GetString().ToString();
 auto object=CefDictionaryValue::Create(),modifiable=CefDictionaryValue::Create();
 object->SetList("languages",split(selectedText));object->SetList("effectiveLanguages",split(effective->GetString().ToString()));object->SetValue("openPDFExternally",pdf);
 modifiable->SetBool("languages",found->second->CanSetPreference("intl.selected_languages"));
 modifiable->SetBool("openPDFExternally",found->second->CanSetPreference("plugins.always_open_pdf_externally"));object->SetDictionary("modifiable",modifiable);
 auto result=CefValue::Create();result->SetDictionary(object);return strdup(CefWriteJSON(result,JSON_WRITER_DEFAULT).ToString().c_str());
}
char *TAEngineUpdatePagePreferences(const char *profile,const char *json) {
 auto failure=[](const char *message)->char*{auto object=CefDictionaryValue::Create();object->SetString("error",message);auto value=CefValue::Create();value->SetDictionary(object);return strdup(CefWriteJSON(value,JSON_WRITER_DEFAULT).ToString().c_str());};
 if(!profile||!json)return failure("Настройки страниц недоступны");auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return failure("Дождись запуска профиля");
 auto parsed=CefParseJSON(json,JSON_PARSER_RFC);if(!parsed||parsed->GetType()!=VTYPE_DICTIONARY)return failure("Неверные параметры страниц");
 auto patch=parsed->GetDictionary();CefDictionaryValue::KeyList keys;patch->GetKeys(keys);
 std::vector<std::pair<std::string,CefRefPtr<CefValue>>> changes,previous;
 for(const auto &key:keys){auto name=key.ToString();std::string preference;auto value=CefValue::Create();
  if(name=="languages"){
   if(patch->GetType(key)!=VTYPE_LIST)return failure("Укажи список языков");auto languages=patch->GetList(key);
   if(languages->GetSize()==0||languages->GetSize()>20)return failure("Выбери от одного до двадцати языков");
   std::string joined;std::set<std::string> seen;
   for(size_t i=0;i<languages->GetSize();++i){
    if(languages->GetType(i)!=VTYPE_STRING)return failure("Неверный код языка");auto text=languages->GetString(i).ToString();
    if(text.size()<2||text.size()>63)return failure("Неверный код языка");size_t segment=0;bool first=true;std::string folded;
    for(unsigned char c:text){
     if(c=='-'){if(segment==0||segment>8||(first&&segment<2))return failure("Неверный код языка");segment=0;first=false;folded+='-';}
     else{bool letter=(c>='a'&&c<='z')||(c>='A'&&c<='Z'),digit=c>='0'&&c<='9';if(!letter&&(!digit||first))return failure("Неверный код языка");++segment;folded+=c>='A'&&c<='Z'?c+('a'-'A'):c;}
    }
    if(segment==0||segment>8||(first&&segment<2)||!seen.insert(folded).second)return failure("Коды языков должны быть корректными и не повторяться");
    if(!joined.empty())joined+=',';joined+=text;
   }
   preference="intl.selected_languages";value->SetString(joined);
  }else if(name=="openPDFExternally"){
   if(patch->GetType(key)!=VTYPE_BOOL)return failure("Нужно указать способ открытия PDF");preference="plugins.always_open_pdf_externally";value->SetBool(patch->GetBool(key));
  }else return failure("Неизвестный параметр страниц");
  if(!found->second->CanSetPreference(preference))return failure("Параметром управляет политика или расширение");
  changes.emplace_back(preference,value);previous.emplace_back(preference,found->second->GetPreference(preference));
 }
 for(size_t i=0;i<changes.size();++i){CefString error;if(!found->second->SetPreference(changes[i].first,changes[i].second,error)){
  bool restored=true;for(size_t j=0;j<i;++j){CefString rollback;restored=found->second->SetPreference(previous[j].first,previous[j].second,rollback)&&restored;}
  return failure(restored?"Не удалось изменить настройки страниц":"Часть параметров изменилась. Обнови настройки.");
 }}
 return TAEngineCopyPagePreferences(profile);
}
struct FontPreference { const char *name; const char *preference; int minimum; int maximum; };
static const FontPreference fontPreferences[] = {
 {"defaultFontSize","webkit.webprefs.default_font_size",10,32},
 {"fixedFontSize","webkit.webprefs.default_fixed_font_size",10,32},
 {"minimumFontSize","webkit.webprefs.minimum_font_size",0,24}
};
char *TAEngineCopyFontPreferences(const char *profile) {
 if(!profile)return nullptr;auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return nullptr;
 auto object=CefDictionaryValue::Create(),modifiable=CefDictionaryValue::Create();
 for(const auto &item:fontPreferences){
  auto value=found->second->GetPreference(item.preference);
  if(!value||value->GetType()!=VTYPE_INT)return nullptr;
  object->SetInt(item.name,value->GetInt());modifiable->SetBool(item.name,found->second->CanSetPreference(item.preference));
 }
 object->SetDictionary("modifiable",modifiable);auto result=CefValue::Create();result->SetDictionary(object);
 return strdup(CefWriteJSON(result,JSON_WRITER_DEFAULT).ToString().c_str());
}
bool TAEngineSetFontPreference(const char *profile,const char *key,int value) {
 if(!profile||!key)return false;auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return false;
 for(const auto &item:fontPreferences)if(std::string(key)==item.name){
  if(value<item.minimum||value>item.maximum||!found->second->CanSetPreference(item.preference))return false;
  auto setting=CefValue::Create();setting->SetInt(value);CefString error;
  return found->second->SetPreference(item.preference,setting,error);
 }
 return false;
}
struct ContentDefault {
 const char *name; cef_content_setting_types_t type; bool permission;
};
static const ContentDefault contentDefaults[] = {
 {"camera",CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA,true},
 {"microphone",CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC,true},
 {"notifications",CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS,true},
 {"javascript",CEF_CONTENT_SETTING_TYPE_JAVASCRIPT,false},
 {"images",CEF_CONTENT_SETTING_TYPE_IMAGES,false},
 {"popups",CEF_CONTENT_SETTING_TYPE_POPUPS,false},
 {"sound",CEF_CONTENT_SETTING_TYPE_SOUND,false},
 {"automaticDownloads",CEF_CONTENT_SETTING_TYPE_AUTOMATIC_DOWNLOADS,true}
};
char *TAEngineCopyContentDefaults(const char *profile) {
 if(!profile)return nullptr;auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return nullptr;
 auto object=CefDictionaryValue::Create();
 for(const auto &item:contentDefaults){
  const auto value=found->second->GetContentSetting("","",item.type);
  const char *name=value==CEF_CONTENT_SETTING_VALUE_ALLOW?"allow":value==CEF_CONTENT_SETTING_VALUE_BLOCK?"block":value==CEF_CONTENT_SETTING_VALUE_ASK?"ask":"default";
  object->SetString(item.name,name);
 }
 auto result=CefValue::Create();result->SetDictionary(object);
 return strdup(CefWriteJSON(result,JSON_WRITER_DEFAULT).ToString().c_str());
}
bool TAEngineSetContentDefault(const char *profile,const char *key,const char *value) {
 if(!profile||!key||!value)return false;auto found=contexts.find(profile);
 if(found==contexts.end()||!readyContexts.contains(profile))return false;
 for(const auto &item:contentDefaults)if(std::string(key)==item.name){
  const std::string choice=value;
  // Sensitive permissions keep per-site consent; never grant all sites access.
  if(choice!="default"&&choice!="block"&&choice!=(item.permission?"ask":"allow"))return false;
  const auto setting=choice=="default"?CEF_CONTENT_SETTING_VALUE_DEFAULT:choice=="block"?CEF_CONTENT_SETTING_VALUE_BLOCK:choice=="ask"?CEF_CONTENT_SETTING_VALUE_ASK:CEF_CONTENT_SETTING_VALUE_ALLOW;
  found->second->SetContentSetting("","",item.type,setting);
  return choice=="default"||found->second->GetContentSetting("","",item.type)==setting;
 }
 return false;
}
class ContextHandler:public CefRequestContextHandler {
 std::string profile_;
 public: explicit ContextHandler(std::string profile):profile_(profile){}
 CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
   CefRefPtr<CefBrowser>,CefRefPtr<CefFrame>,CefRefPtr<CefRequest> request,
   bool,bool isDownload,const CefString &initiator,bool &) override {
  if (isDownload) return new DownloadThreatGuard(profile_);
  return ProtectRequest(request, initiator);
 }
 void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
  // An explicit dark profile overrides the native theme, including in client hints.
  if(!IsPrivateSession()&&context->GetChromeColorSchemeMode()==CEF_COLOR_VARIANT_DARK)
   context->SetChromeColorScheme(CEF_COLOR_VARIANT_LIGHT,context->GetChromeColorSchemeColor());
  if(EngineFeature(@"sessionStorageRestore")) {
   auto desired=savedStorageTabs.find(profile_);
   if(desired!=savedStorageTabs.end()&&!ApplyStorageTabs(context,desired->second))
    Emit(@{@"event":@"error",@"tab":@"",@"value":@"Не удалось сохранить данные вкладок"});
  }
  // TAIGA opens private windows in an isolated OTR process; Chrome's own window
  // command cannot participate in that lifecycle and remains unavailable.
  auto incognito=CefValue::Create();incognito->SetInt(1);CefString preferenceError;
  if(!context->SetPreference("incognito.mode_availability",incognito,preferenceError))
   Emit(@{@"event":@"error",@"tab":@"",@"value":S("Incognito availability: "+preferenceError.ToString())});
  // Match the native address bar. Preserve any explicit engine choice made in
  // Chromium settings; an empty registered dictionary means fallback Google.
  const char *searchPreference="default_search_provider_data.template_url_data";
  auto currentSearch=context->GetPreference(searchPreference);
  if(auto desired=desiredSearchProviders.find(profile_);desired!=desiredSearchProviders.end()) {
   SetSearchProvider(context,desired->second);
  } else if(currentSearch&&currentSearch->GetType()==VTYPE_DICTIONARY&&currentSearch->GetDictionary()->GetSize()==0) {
   auto data=CefDictionaryValue::Create();
   data->SetString("short_name","Яндекс");data->SetString("keyword","yandex.ru");
   data->SetString("url","https://yandex.ru/search/?text={searchTerms}");
   auto encodings=CefListValue::Create();encodings->SetString(0,"UTF-8");data->SetList("input_encodings",encodings);
   auto value=CefValue::Create();value->SetDictionary(data);
   if(!context->SetPreference(searchPreference,value,preferenceError))
    Emit(@{@"event":@"error",@"tab":@"",@"value":S("Default search provider: "+preferenceError.ToString())});
  }
  // Imported MV3 packages use Chrome's supported unpacked-extension mode.
  // This profile preference also removes only the developer-mode disable reason;
  // a user-disabled extension remains disabled.
  PrepareExtensionPreferences(context);
  contexts[profile_]=context; readyContexts.insert(profile_);
  std::vector<std::pair<std::string,Pending>> queue;
  for(auto &[id,p]:pending)if(p.profile==profile_)queue.push_back({id,p});
  for(auto &[id,p]:queue)if(pending.erase(id))CreateView(id,profile_,p.url,p.generation,p.navigation);
 }
 IMPLEMENT_REFCOUNTING(ContextHandler);
};
bool TAEngineSaveSessionStorageTabs(const char *profile,const char *json) {
 if(!EngineFeature(@"sessionStorageRestore"))return false;
 const std::string owner=profile;
 if(owner!="personal"&&owner!="work"&&owner!="agent")return false;
 auto parsed=CefParseJSON(json,JSON_PARSER_RFC);
 auto list=parsed&&parsed->GetType()==VTYPE_LIST?parsed->GetList():nullptr;
 if(!list||list->GetSize()>4096)return false;
 std::vector<std::string> ids;std::set<std::string> unique;
 for(size_t i=0;i<list->GetSize();++i) {
  if(list->GetType(i)!=VTYPE_STRING)return false;
  auto id=list->GetString(i).ToString();
  if(id.empty()||id.size()>512||id.find('\0')!=std::string::npos||!unique.insert(id).second)return false;
  ids.push_back(std::move(id));
 }
 // The final Swift checkpoint runs after CEF's last browser has released its
 // request contexts. Its durable saved set was applied before closing began;
 // keep the queued set without dereferencing a destroyed context at didExit.
 if(readyContexts.contains(owner)) {
  auto context=contexts.find(owner);
  if(context==contexts.end()||!context->second||!ApplyStorageTabs(context->second,ids))return false;
 }
 savedStorageTabs[owner]=std::move(ids);return true;
}
void TAEngineCreateWithNavigation(const char *id,const char *profile,const char *url,const char *generation,const char *navigation) {
 if(tabs.count(id)||pending.count(id)||!mainNative||quitting)return;
 PrepareAudioOutputComponent(url);
 std::string key=profile;
 if(readyContexts.count(key)){CreateView(id,key,url,generation,navigation);return;}
 pending[id]={key,url,generation,navigation};
 if(!contexts.count(key)) {
  CefRequestContextSettings settings;
  // Chrome's global context follows its initial profile, which may be Work or
  // Agent after a restart. Resolve all logical profiles by their own disk path.
  NSString *folder=key=="personal"?@"Default":S(key);
  if(!IsPrivateSession())CefString(&settings.cache_path)=[[engineRoot stringByAppendingPathComponent:folder] UTF8String];
  settings.persist_session_cookies=!IsPrivateSession(); contexts[key]=CefRequestContext::CreateContext(settings,new ContextHandler(key));
 }
}
void TAEngineCreate(const char *id,const char *profile,const char *url,const char *generation) {
 TAEngineCreateWithNavigation(id,profile,url,generation,"");
}
bool TAEngineIsPrivateContext(const char *profile) {
 auto found=contexts.find(profile);
 return IsPrivateSession()&&found!=contexts.end()&&found->second&&found->second->GetCachePath().empty();
}
char *TAEngineCopyNavigation(const char *id) {
 auto browser=Browser(id);
 if(!browser||browser->IsLoading())return nullptr;
 CefRefPtr<NavigationEntries> snapshot=new NavigationEntries(true);
 browser->GetHost()->GetNavigationEntries(snapshot,false);
 if(snapshot->selected<0)return nullptr;
 NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"selected":@(snapshot->selected),@"entries":snapshot->entries} options:0 error:nil];
 NSString *json=data?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:nil;
 return json?strdup(json.UTF8String):nullptr;
}
static BeforeUnloadDialog *FindBeforeUnload(const char *id,const char *generation) {
 if(!id||!generation||!CefCurrentlyOn(TID_UI))return nullptr;
 auto found=tabs.find(id);
 if(found==tabs.end()||found->second.generation!=generation||!found->second.beforeUnload.alert)return nullptr;
 return &found->second.beforeUnload;
}
static NSWindow *ReadyBeforeUnloadSheet(const BeforeUnloadDialog &dialog) {
 if(dialog.responding||!mainNative)return nil;
 NSWindow *sheet=dialog.alert.window;
 return mainNative.attachedSheet==sheet&&sheet.sheetParent==mainNative&&!sheet.attachedSheet?sheet:nil;
}
char *TAEngineCopyBeforeUnload(const char *id,const char *generation) {
 auto dialog=FindBeforeUnload(id,generation);
 if(!dialog)return nullptr;
 auto fields=CefDictionaryValue::Create();
 fields->SetString("dialogID",dialog->id);
 fields->SetBool("reload",dialog->reload);
 fields->SetBool("ready",ReadyBeforeUnloadSheet(*dialog)!=nil);
 auto result=CefValue::Create();result->SetDictionary(fields);
 return strdup(CefWriteJSON(result,JSON_WRITER_DEFAULT).ToString().c_str());
}
bool TAEngineRespondBeforeUnload(const char *id,const char *generation,const char *dialogID,bool accept) {
 auto dialog=FindBeforeUnload(id,generation);
 if(!dialog||!dialogID||dialog->id!=dialogID)return false;
 NSWindow *sheet=ReadyBeforeUnloadSheet(*dialog);
 if(!sheet)return false;
 dialog->responding=true;
 [mainNative endSheet:sheet returnCode:accept?NSAlertFirstButtonReturn:NSAlertSecondButtonReturn];
 return true;
}
int TAEngineNavigationCount(const char *id,const char *expectedURL) {
 auto browser=Browser(id);
 if(!browser||browser->IsLoading())return 0;
 auto frame=browser->GetMainFrame();
 if(!frame||frame->GetURL().ToString()!=expectedURL)return 0;
 CefRefPtr<NavigationEntries> probe=new NavigationEntries(false);
 browser->GetHost()->GetNavigationEntries(probe,true);
 return probe->selected>=0?probe->total:0;
}
static bool ChangeInactivePage(const char *id,const char *generation,const char *expectedURL,int entryCount,const char *frameProof,int request,bool freeze) {
 if(!EngineFeature(@"retainedTabDiscard")||!CefCurrentlyOn(TID_UI))return false;
 if(selected==id&&(!freeze||!mainNative||(!NSApp.isHidden&&mainNative.isVisible&&!mainNative.isMiniaturized)))return false;
 if(freeze&&!EngineFeature(@"allFrameMemoryInspection"))return false;
 auto tab=tabs.find(id);
 if(tab==tabs.end()||tab->second.generation!=generation||tab->second.closeRequested)return false;
 auto browser=Browser(id);
 if(!browser)return false;
 auto params=CefDictionaryValue::Create();
 params->SetString("url",expectedURL);params->SetInt("entryCount",entryCount);
 if(frameProof&&*frameProof)params->SetString("frameProof",frameProof);
 auto host=browser->GetHost();
 CefRefPtr<RetainedDiscardResult> observer=new RetainedDiscardResult(freeze?"frozen":"discarded");
 auto registration=host->AddDevToolsMessageObserver(observer);
 // The engine checks visibility and the inspected document on its UI thread.
 const int assigned=host->ExecuteDevToolsMethod(request,freeze?"TAIGA.freezeInactive":"TAIGA.discardInactive",params);
 return assigned>0&&observer->acceptedRequest==assigned;
}
bool TAEngineDiscardInactive(const char *id,const char *generation,const char *expectedURL,int entryCount,const char *frameProof,int request) {
 return ChangeInactivePage(id,generation,expectedURL,entryCount,frameProof,request,false);
}
bool TAEngineFreezeInactive(const char *id,const char *generation,const char *expectedURL,int entryCount,const char *frameProof,int request) {
 return ChangeInactivePage(id,generation,expectedURL,entryCount,frameProof,request,true);
}
static void RevealEmbeddedContent(TabHandle &tab) {
 if(!tab.awaitingFirstShow)return;
 NSView *handle=(__bridge NSView*)tab.window->GetWindowHandle();
 handle.hidden=NO;
 tab.awaitingFirstShow=false;
}
void TAEngineWakeDiscarded(const char *id,const char *url,int request) {
 if(!EngineFeature(@"retainedTabDiscard"))return;
 if(auto browser=Browser(id)){
  auto params=CefDictionaryValue::Create();
  params->SetString("url",url);
  browser->GetHost()->ExecuteDevToolsMethod(request,"TAIGA.wakeDiscarded",params);
 }
}
void TAEngineSelect(const char *id,const char *wakeURL,int wakeRequest) {
 selected=id;
 if(wakeURL)TAEngineWakeDiscarded(id,wakeURL,wakeRequest);
 const bool hidden=EmbeddedSurfacesHidden();
 for(auto &[key,tab]:tabs)if(tab.window){
  if(key==selected&&!hidden){
   RevealEmbeddedContent(tab);tab.window->Show();tab.view->RequestFocus();
  }else tab.window->Hide();
 }
 auto active=tabs.find(selected);
 const bool showNative=active!=tabs.end()&&active->second.nativeBrowser&&(!active->second.embeddedNative||!hidden);
 NSWindow *activeNative=showNative?BrowserNativeWindow(active->second.nativeBrowser):nil;
 for(auto &[key,tab]:tabs)if(tab.embeddedNative&&tab.nativeBrowser){NSWindow *window=BrowserNativeWindow(tab.nativeBrowser);if(window!=activeNative)[window orderOut:nil];}
 if(showNative){
  auto browser=active->second.nativeBrowser;browser->GetHost()->SetFocus(true);
  NSWindow *window=BrowserNativeWindow(browser);[window makeKeyAndOrderFront:nil];
  if(active->second.embeddedNative&&window.parentWindow!=mainNative)[mainNative addChildWindow:window ordered:NSWindowAbove];
 }
 if(selected.empty())dispatch_async(dispatch_get_main_queue(),^{
  if(selected.empty()&&(!NSApp.keyWindow||!NSApp.keyWindow.isVisible)&&mainNative.isVisible&&!mainNative.isMiniaturized)[mainNative makeKeyWindow];
 });
}
void TAEngineHideEmbeddedSurfaces(void) {
 // AppKit hides the parent on minimize without updating the child widget's
 // requested visibility. Hide the widget explicitly so its page is notified.
 for(auto &[key,tab]:tabs){
  if(tab.window)tab.window->Hide();
  else if(tab.embeddedNative&&tab.nativeBrowser)[BrowserNativeWindow(tab.nativeBrowser) orderOut:nil];
 }
}
void TAEngineSetEmbeddedOcclusion(bool occluded) {
 if(embeddedOccluded==occluded)return;
 embeddedOccluded=occluded;
 if(occluded)TAEngineHideEmbeddedSurfaces();
}
bool TAEngineAwaitsFirstEmbeddedShow(const char *id) {
 auto it=tabs.find(id);
 return it!=tabs.end()&&it->second.awaitingFirstShow;
}
bool TAEnginePointerSurfaceIsHidden(const char *id) {
 auto browser = Browser(id);
 if (!browser) return false;
 NSView *view = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
 NSWindow *window = view.window;
 return window && (NSApp.isHidden || !window.isVisible || window.isMiniaturized ||
                   view.hiddenOrHasHiddenAncestor);
}
void TAEngineNavigate(const char *id,const char *url) {
 auto waiting=pending.find(id);
 if(waiting!=pending.end()){waiting->second.url=url;waiting->second.navigation.clear();}
 if(auto b=Browser(id))b->GetMainFrame()->LoadURL(url);
}
void TAEngineExitPageFullscreen(const char *id) {
 if(auto browser=Browser(id))browser->GetHost()->ExitFullscreen(false);
}
void TAEngineFocus(const char *id) {
 if(auto browser=Browser(id)) { [BrowserNativeWindow(browser) makeKeyAndOrderFront:nil];browser->GetHost()->SetFocus(true); }
}
bool TAEngineHasDeveloperTools(const char *id) {
 auto browser=Browser(id);return browser&&browser->GetHost()->HasDevTools();
}
static NSString *SiteOrigin(CefRefPtr<CefBrowser> browser) {
 if(!browser||!browser->GetMainFrame())return nil;
 NSURLComponents *parts=[NSURLComponents componentsWithString:S(browser->GetMainFrame()->GetURL().ToString())];
 if(!parts.host.length||![@[@"http",@"https"] containsObject:parts.scheme.lowercaseString])return nil;
 parts.user=nil;parts.password=nil;parts.path=@"";parts.query=nil;parts.fragment=nil;
 return parts.URL.absoluteString;
}
static const char *ContentValueName(cef_content_setting_values_t value) {
 return value==CEF_CONTENT_SETTING_VALUE_ALLOW?"allow":value==CEF_CONTENT_SETTING_VALUE_BLOCK?"block":value==CEF_CONTENT_SETTING_VALUE_ASK?"ask":"default";
}
char *TAEngineCopySitePermissions(const char *id,const char *generation) {
 if(!id||!generation)return nullptr;auto found=tabs.find(id);
 if(found==tabs.end()||found->second.generation!=generation)return nullptr;
 auto browser=Browser(id);NSString *origin=SiteOrigin(browser);if(!origin)return nullptr;
 auto context=browser->GetHost()->GetRequestContext();
 auto object=CefDictionaryValue::Create(),values=CefDictionaryValue::Create(),defaults=CefDictionaryValue::Create();
 for(const auto &item:contentDefaults){
  values->SetString(item.name,ContentValueName(context->GetContentSetting(origin.UTF8String,origin.UTF8String,item.type)));
  defaults->SetString(item.name,ContentValueName(context->GetContentSetting("","",item.type)));
 }
 object->SetString("origin",origin.UTF8String);object->SetDictionary("values",values);object->SetDictionary("defaults",defaults);
 auto result=CefValue::Create();result->SetDictionary(object);
 return strdup(CefWriteJSON(result,JSON_WRITER_DEFAULT).ToString().c_str());
}
bool TAEngineSetSitePermission(const char *id,const char *generation,const char *expectedOrigin,const char *key,const char *value) {
 if(!id||!generation||!expectedOrigin||!key||!value)return false;auto found=tabs.find(id);
 if(found==tabs.end()||found->second.generation!=generation)return false;
 auto browser=Browser(id);NSString *origin=SiteOrigin(browser);
 if(!origin||![origin isEqualToString:S(expectedOrigin)])return false;
 for(const auto &item:contentDefaults)if(std::string(key)==item.name){
  const std::string choice=value;
  if(choice!="default"&&choice!="allow"&&choice!="block"&&!(item.permission&&choice=="ask"))return false;
  const auto setting=choice=="default"?CEF_CONTENT_SETTING_VALUE_DEFAULT:choice=="block"?CEF_CONTENT_SETTING_VALUE_BLOCK:choice=="ask"?CEF_CONTENT_SETTING_VALUE_ASK:CEF_CONTENT_SETTING_VALUE_ALLOW;
  auto context=browser->GetHost()->GetRequestContext();
  context->SetContentSetting(origin.UTF8String,origin.UTF8String,item.type,setting);
  return choice=="default"||context->GetContentSetting(origin.UTF8String,origin.UTF8String,item.type)==setting;
 }
 return false;
}
char *TAEngineCopyPageInformation(const char *id) {
 auto browser=Browser(id);if(!browser)return nullptr;
 auto entry=browser->GetHost()->GetVisibleNavigationEntry();
 auto ssl=entry?entry->GetSSLStatus():nullptr;
 auto certificate=ssl?ssl->GetX509Certificate():nullptr;
 const int errors=ssl?(static_cast<int>(ssl->GetCertStatus())&0xffff):0;
 NSMutableDictionary *info=[@{@"url":S(browser->GetMainFrame()->GetURL().ToString()),
   @"secure":@(ssl&&ssl->IsSecureConnection()&&errors==0),@"certificateErrors":@(errors),
   @"mixedContent":@(ssl?static_cast<int>(ssl->GetContentStatus()):0),@"audioMuted":@(browser->GetHost()->IsAudioMuted())} mutableCopy];
 if(certificate){
  if(auto issuer=certificate->GetIssuer())info[@"issuer"]=S(issuer->GetDisplayName().ToString());
  if(auto subject=certificate->GetSubject())info[@"subject"]=S(subject->GetDisplayName().ToString());
 }
 NSData *data=[NSJSONSerialization dataWithJSONObject:info options:0 error:nil];
 if(!data)return nullptr;return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
}
void TAEngineSetAudioMuted(const char *id,bool muted) {
 if(!id)return;desiredTabMuted[id]=muted;
 if(auto browser=Browser(id))browser->GetHost()->SetAudioMuted(muted);
}
bool TAEngineStartTaskMonitor() {
 if(quitting)return false;
 if(!taskMonitor)taskMonitor=CefTaskManager::GetTaskManager();
 return taskMonitor!=nullptr;
}
void TAEngineStopTaskMonitor() { taskMonitor=nullptr; }
char *TAEngineCopyTasks() {
 if(!taskMonitor||quitting)return nullptr;
 CefTaskManager::TaskIdList identifiers;
 if(!taskMonitor->GetTaskIdsList(identifiers))return nullptr;
 std::map<int64_t,std::string> owners;
 for(auto &[id,handle]:tabs)if(auto browser=Browser(id.c_str()))owners[taskMonitor->GetTaskIdForBrowserId(browser->GetIdentifier())]=id;
 NSMutableArray *rows=[NSMutableArray array];
 for(auto id:identifiers){
  if(rows.count>=4096)break;
  CefTaskInfo info;if(!taskMonitor->GetTaskInfo(id,info))continue;
  NSMutableDictionary *row=[@{@"id":S(std::to_string(id)),@"type":@(info.type),
   @"title":info.type==CEF_TASK_TYPE_BROWSER?@"TAIGA":S(CefString(&info.title).ToString()),
   @"killable":@(info.is_killable!=0),@"cpu":@(std::isfinite(info.cpu_usage)?info.cpu_usage:0),
   @"memory":@(info.memory),@"gpuMemory":@(info.gpu_memory),@"sharedGPUMemory":@(info.is_gpu_memory_inflated!=0)} mutableCopy];
  if(auto owner=owners.find(id);owner!=owners.end())row[@"tabID"]=S(owner->second);
  [rows addObject:row];
 }
 NSData *data=[NSJSONSerialization dataWithJSONObject:rows options:0 error:nil];
 return data?strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String):nullptr;
}
bool TAEngineEndTask(const char *value) {
 if(!taskMonitor||quitting||!value)return false;
 const auto length=std::strlen(value);if(length==0||length>20)return false;
 int64_t id=0;const auto parsed=std::from_chars(value,value+length,id);
 if(parsed.ec!=std::errc()||parsed.ptr!=value+length)return false;
 CefTaskInfo info;return taskMonitor->GetTaskInfo(id,info)&&info.is_killable&&taskMonitor->KillTask(id);
}
bool TAEngineDeveloperTools(const char *id,int operation,int x,int y) {
 auto browser=Browser(id);if(!browser||quitting)return false;
 if(operation==0)return browser->GetHost()->HasDevTools();
 if(operation==2){browser->GetHost()->CloseDevTools();return true;}
 if(operation!=1)return false;
 auto owner=ProfileFor(browser);if(owner.empty())return false;
 const std::string name="devtools-"+std::string(NSUUID.UUID.UUIDString.UTF8String);
 browser->GetHost()->ShowDevTools(CefWindowInfo(),new Client(name,"","",false,"",false,true,owner),
                                 CefBrowserSettings(),x>=0&&y>=0?CefPoint(x,y):CefPoint());
 return true;
}
void TAEngineAction(const char *id,int action) { if(auto b=Browser(id)) { if(action==0)b->GoBack(); else if(action==1)b->GoForward(); else if(action==2)b->Reload(); else if(action==3)b->StopLoad(); else if(action==4)TAEngineDeveloperTools(id,1,-1,-1); else if(action==5){auto handle=tabs.find(id);if(handle!=tabs.end()&&handle->second.window)handle->second.window->Activate();[BrowserNativeWindow(b) makeKeyAndOrderFront:nil];b->GetHost()->SetFocus(true);b->GetHost()->Print();}else if(action==10){if(auto frame=b->GetFocusedFrame())frame->Paste();}else if(action==6)b->ReloadIgnoreCache();else if(action>=7&&action<=9){auto command=action==7?CEF_ZOOM_COMMAND_IN:action==8?CEF_ZOOM_COMMAND_OUT:CEF_ZOOM_COMMAND_RESET;if(b->GetHost()->CanZoom(command))b->GetHost()->Zoom(command); } } }
void TAEngineFind(const char *id,const char *query,bool forward,bool next) { if(auto b=Browser(id)){if(!*query)b->GetHost()->StopFinding(true);else b->GetHost()->Find(query,forward,false,next);} }
void TAEngineSuspend(const char *id) { auto it=tabs.find(id);if(it==tabs.end())return;it->second.suspensionRequested=true;TAEngineClose(id); }
void TAEngineClose(const char *id) {
 auto p=pending.find(id);if(p!=pending.end()) {std::string generation=p->second.generation;pending.erase(p);desiredTabMuted.erase(id);Emit(@{@"event":@"closed",@"tab":@(id),@"generation":S(generation)});return;}
 if(tabs.count(id))tabs[id].closeRequested=true;
 if(auto b=Browser(id))b->GetHost()->CloseBrowser(false);
}
bool TAEngineDownloadAction(const char *profile,int id,int action) {
 auto it=activeDownloads.find({profile,id});if(it==activeDownloads.end())return false;
 auto callback=it->second;
 if(action==0)callback->Pause();else if(action==1)callback->Resume();else if(action==2)callback->Cancel();else return false;
 return true;
}
void TAEnginePlace(const char *id,double x,double y,double w,double h,bool visible) {
 auto it=tabs.find(id);if(it==tabs.end())return;
 const bool hidden=EmbeddedSurfacesHidden();
 visible=visible&&!hidden;
 if(!it->second.window){
  if(!it->second.embeddedNative||!it->second.nativeBrowser)return;
  NSWindow *window=BrowserNativeWindow(it->second.nativeBrowser);if(!window)return;
  if(visible){NSRect target=NSMakeRect(x,y,std::max(1.0,w),std::max(1.0,h));if(!NSEqualRects(window.frame,target))[window setFrame:target display:YES];if(!window.isVisible)[window orderFront:nil];if(window.parentWindow!=mainNative)[mainNative addChildWindow:window ordered:NSWindowAbove];}
  else {auto active=tabs.find(selected);NSWindow *selectedWindow=active!=tabs.end()&&active->second.nativeBrowser?BrowserNativeWindow(active->second.nativeBrowser):nil;if(hidden||window!=selectedWindow)[window orderOut:nil];}
  return;
 }
 NSView *handle=(__bridge NSView*)it->second.window->GetWindowHandle();
 NSRect target=NSMakeRect(x,y,std::max(1.0,w),std::max(1.0,h));
 // Hiding a panel must not collapse its responsive viewport to 1x1.
 if(visible&&!NSEqualRects(handle.window.frame,target)) [handle.window setFrame:target display:YES];
 if(visible)RevealEmbeddedContent(it->second);
 if(visible&&!it->second.window->IsVisible()){it->second.window->Show();it->second.view->RequestFocus();}
 else if(!visible&&it->second.window->IsVisible())it->second.window->Hide();
 // Chromium may reset native parentage while showing its widget. Attach after Show.
 if(visible&&handle.window.parentWindow!=mainNative) [mainNative addChildWindow:handle.window ordered:NSWindowAbove];
}
void TAEngineDevTools(const char *id,int request,const char *method,const char *params) {
 if(auto b=Browser(id)) { if(!tabs[id].observer)tabs[id].observer=b->GetHost()->AddDevToolsMessageObserver(new DevObserver(id,tabs[id].generation)); auto value=CefParseJSON(params,JSON_PARSER_RFC); b->GetHost()->ExecuteDevToolsMethod(request,method,value&&value->GetType()==VTYPE_DICTIONARY?value->GetDictionary():nullptr); }
 else {
  std::string generation;auto tab=tabs.find(id);auto waiting=pending.find(id);
  if(tab!=tabs.end())generation=tab->second.generation;else if(waiting!=pending.end())generation=waiting->second.generation;
  Emit(@{@"event":@"devtools",@"tab":@(id),@"generation":S(generation),@"id":@(request),@"success":@NO,@"payload":@"{\"message\":\"Tab is not ready\"}"});
 }
}
void TAEngineDevToolsSession(const char *id,int request,const char *session,const char *method,const char *params) {
 auto b=Browser(id);
 if(!b){TAEngineDevTools(id,request,method,params);return;}
 if(!tabs[id].observer)tabs[id].observer=b->GetHost()->AddDevToolsMessageObserver(new DevObserver(id,tabs[id].generation));
 auto message=CefDictionaryValue::Create();message->SetInt("id",request);message->SetString("method",method);message->SetString("sessionId",session);
 auto parsed=CefParseJSON(params,JSON_PARSER_RFC);if(parsed&&parsed->GetType()==VTYPE_DICTIONARY)message->SetDictionary("params",parsed->GetDictionary());
 auto value=CefValue::Create();value->SetDictionary(message);auto json=CefWriteJSON(value,JSON_WRITER_DEFAULT).ToString();
 if(!b->GetHost()->SendDevToolsMessage(json.data(),json.size()))Emit(@{@"event":@"devtools",@"tab":@(id),@"generation":S(tabs[id].generation),@"id":@(request),@"success":@NO,@"payload":@"{\"message\":\"Chromium rejected the session command\"}"});
}

bool TAEngineOwnsSurface(void *value) {
 NSWindow *candidate=(__bridge NSWindow*)value;
 for(auto &[id,tab]:tabs){
  if(tab.window){NSView *view=(__bridge NSView*)tab.window->GetWindowHandle();if(view.window==candidate)return true;}
  if(tab.nativeBrowser&&BrowserNativeWindow(tab.nativeBrowser)==candidate)return true;
 }
 return false;
}

bool TAEngineKeychainUIBlocked(void) {
 #pragma clang diagnostic push
 #pragma clang diagnostic ignored "-Wdeprecated-declarations"
 Boolean allowed=true;OSStatus status=SecKeychainGetUserInteractionAllowed(&allowed);return status==errSecSuccess&&!allowed;
 #pragma clang diagnostic pop
}
void TAEngineQuit(void) {
 if(quitting)return; quitting=true; pending.clear();
 if(liveBrowsers.empty()){loopEnding=true;contexts.clear();CefQuitMessageLoop();return;}
 std::vector<CefRefPtr<CefBrowser>> browsers; for(auto &[id,b]:liveBrowsers)browsers.push_back(b);
 for(auto b:browsers)b->GetHost()->CloseBrowser(false);
}
@interface TAApplication:NSApplication<CefAppProtocol> { BOOL handling_; }
@end
@implementation TAApplication
-(BOOL)isHandlingSendEvent{return handling_;}
-(void)setHandlingSendEvent:(BOOL)value{handling_=value;}
-(void)sendEvent:(NSEvent*)event {
 CefScopedSendingEvent scoped;
 // Native Chrome/Menu accelerators can consume these before OnPreKeyEvent
 // and the local monitor. Use physical bracket keys across keyboard layouts.
 NSUInteger chord=event.modifierFlags&(NSEventModifierFlagCommand|NSEventModifierFlagShift|NSEventModifierFlagControl|NSEventModifierFlagOption);
 // Editor shortcuts belong to the inspector while its window is focused.
 if([NSApp.keyWindow.identifier isEqualToString:@"taiga.developer-tools"]&&
    !(event.modifierFlags&NSEventModifierFlagCommand&&event.keyCode==12)){
  [super sendEvent:event];return;
 }
 if(event.type==NSEventTypeKeyDown&&chord==(NSEventModifierFlagCommand|NSEventModifierFlagShift)&&(event.keyCode==30||event.keyCode==33)&&TAHandleKey(event.keyCode==30?221:219,3))return;
 // Chrome-created native windows dispatch their accelerators before AppKit's
 // fallback menu path. Keep TAIGA's native menu authoritative in every window.
 if(event.type==NSEventTypeKeyDown&&(event.modifierFlags&NSEventModifierFlagCommand)&&[NSApp.mainMenu performKeyEquivalent:event])return;
 [super sendEvent:event];
}
-(void)terminate:(id)sender{TAWantsQuit();}
@end
static void ShowStartupError(NSString *message, NSString *detail) {
 [TAApplication sharedApplication];
 [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
 [NSApp finishLaunching];
 NSAlert *alert = [NSAlert new]; alert.messageText = message; alert.informativeText = detail;
 [alert runModal];
}
int main(int argc,char **argv) {
 PrivateRoot privateRoot;
 @autoreleasepool {
  for(int i=1;i<argc;++i) {
   NSString *argument=[NSString stringWithUTF8String:argv[i]];
   NSString *prefix=@"--taiga-private-session=";
   if(![argument hasPrefix:prefix])continue;
   NSUUID *identifier=[[NSUUID alloc]initWithUUIDString:[argument substringFromIndex:prefix.length]];
   if(!identifier||privateSupport)return 1;
   privateSupport=[NSTemporaryDirectory() stringByAppendingPathComponent:[@"taiga-private-" stringByAppendingString:identifier.UUIDString]];
   if(mkdir(privateSupport.fileSystemRepresentation,0700)!=0)return 1;
   privateRoot.owned=true;
  }
 }
 #pragma clang diagnostic push
 #pragma clang diagnostic ignored "-Wdeprecated-declarations"
 SecKeychainSetUserInteractionAllowed(false);
 #pragma clang diagnostic pop
 @autoreleasepool {
  NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
  NSMutableDictionary *arguments=[[defaults volatileDomainForName:NSArgumentDomain] mutableCopy];
  arguments[@"AppleLanguages"]=@[EnglishUI()?@"en":@"ru"];
  [defaults setVolatileDomain:arguments forName:NSArgumentDomain];
  // Isolated native tests own their session data and must not reuse AppKit's
  // bundle-wide crash history from another disposable run. This documented
  // AppKit test default is transient and never changes normal browser launches.
  // https://developer.apple.com/library/archive/releasenotes/AppKit/RN-AppKitOlderNotes/
  if(IsIsolatedMaintenanceLaunch()||IsPrivateSession())
   [NSUserDefaults.standardUserDefaults registerDefaults:@{@"ApplePersistenceIgnoreState":@YES}];
  NSString *support = SupportDirectory();
  [[NSFileManager defaultManager] createDirectoryAtPath:support withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
  int transferExit = 0;
  if (!IsPrivateSession()&&TAStorageAcceptTransfer(argc, argv, support, &transferExit)) return transferExit;
  static TAInstanceLock profileLock;
  int lockStatus = profileLock.acquire([[support stringByAppendingPathComponent:@".instance.lock"] fileSystemRepresentation]);
  if (lockStatus) {
   if (lockStatus == EINPROGRESS) ShowStartupError(@"Обновление TAIGA не завершено", @"Заверши восстановление обновления, чтобы открыть сохранённый профиль.");
   else ShowStartupError((lockStatus == EWOULDBLOCK || lockStatus == EAGAIN) ? @"Профиль TAIGA сейчас занят" : @"Не удалось открыть профиль TAIGA",
    @"Дождись завершения обновления или закрой другую копию TAIGA и повтори запуск.");
   return 1;
  }
  int storageStatus = IsPrivateSession()?0:TAStoragePrepare(support);
  if (storageStatus) {
   ShowStartupError(@"Хранилище TAIGA недоступно", [NSString stringWithFormat:@"Не удалось открыть защищённые данные (%d). Запусти предыдущую версию и установи обновление через неё, чтобы сохранить входы на сайты.", storageStatus]);
   return 1;
  }
 }
 CefScopedLibraryLoader loader; if(!loader.LoadInMain())return 1;
 @autoreleasepool {
  [TAApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
  applicationDelegate=[TAAppDelegate new];NSApp.delegate=applicationDelegate;
  CefSettings settings; settings.no_sandbox=false; settings.log_severity=LOGSEVERITY_WARNING;
  settings.windowless_rendering_enabled=true;
  // The offscreen translator enables windowless rendering globally. A zero
  // default can leave the document canvas transparent before CEF binds a view.
  settings.background_color=CefColorSetARGB(255,255,255,255);
  NSString *root=[SupportDirectory() stringByAppendingPathComponent:@"Chromium"];
  [[NSFileManager defaultManager] createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
  // CEF resolves symlinks only for paths that already exist. Derive new
  // profile paths from the same resolved root before CEF compares them.
  char resolved[PATH_MAX];
  if(!realpath(root.fileSystemRepresentation,resolved)) {
   ShowStartupError(@"Хранилище TAIGA недоступно", @"Не удалось открыть папку профилей.");
   return 1;
  }
  engineRoot=[[NSFileManager defaultManager] stringWithFileSystemRepresentation:resolved length:std::strlen(resolved)];
  CefString(&settings.root_cache_path)=engineRoot.UTF8String;
  if(!IsPrivateSession())CefString(&settings.cache_path)=[[engineRoot stringByAppendingPathComponent:@"personal"] UTF8String];
  CefString(&settings.log_file)=[[engineRoot stringByAppendingPathComponent:@"engine.log"] UTF8String];
  CefString(&settings.locale)=EnglishUI()?"en-US":"ru";
  settings.persist_session_cookies=!IsPrivateSession();
  NSString *identity=NSBundle.mainBundle.bundleIdentifier?:@"app.taiga.browser";
  if(!IsPrivateSession()) {
   CefString(&settings.keychain_service_name)=TAStorageService().UTF8String;
   CefString(&settings.keychain_account_name)=identity.UTF8String;
  }
  if(!CefInitialize(CefMainArgs(argc,argv),settings,new App(),nullptr))return CefGetExitCode();
  CefRunMessageLoop(); TAWillExit(); taskMonitor=nullptr; CefShutdown();
 }
 return 0;
}
