// Included by Engine.mm to share only the native shutdown and event lifecycle.
namespace {
constexpr char kOfflineTranslationOrigin[] = "https://taiga-translation.invalid";
constexpr char kOfflineTranslationPage[] = "https://taiga-translation.invalid/";

using OfflineFiles = std::map<std::string, std::pair<std::string, std::string>>;

class OfflineTranslationFiles final : public CefRequestContextHandler, public CefResourceRequestHandler {
 public:
  explicit OfflineTranslationFiles(OfflineFiles files) : files_(std::move(files)) {}

  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest>,
      bool, bool, const CefString&, bool& disable_default_handling) override {
    disable_default_handling = true;
    return this;
  }

  CefRefPtr<CefResourceHandler> GetResourceHandler(
      CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request) override {
    const auto url = request->GetURL().ToString();
    if (request->GetMethod() != "GET" || !url.starts_with(kOfflineTranslationOrigin)) return nullptr;
    const auto entry = files_.find(url.substr(sizeof(kOfflineTranslationOrigin) - 1));
    if (entry == files_.end()) return nullptr;
    const auto& [path, mime] = entry->second;
    auto reader = CefStreamReader::CreateForFile(path);
    if (!reader) return nullptr;
    CefResponse::HeaderMap headers;
    headers.emplace("Cache-Control", "no-store");
    headers.emplace("X-Content-Type-Options", "nosniff");
    headers.emplace("Content-Security-Policy",
                    "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; "
                    "connect-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'");
    return new CefStreamResourceHandler(200, "OK", mime, std::move(headers), reader);
  }

 private:
  const OfflineFiles files_;
  IMPLEMENT_REFCOUNTING(OfflineTranslationFiles);
};

class OfflineTranslationJob;
std::map<std::string, CefRefPtr<OfflineTranslationJob>> offlineTranslationJobs;

class OfflineTranslationJob final : public CefClient, public CefLifeSpanHandler, public CefRenderHandler,
                                    public CefLoadHandler, public CefRequestHandler, public CefDevToolsMessageObserver {
 public:
  OfflineTranslationJob(std::string id, std::string request)
      : id_(std::move(id)), request_(std::move(request)) {}

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefRenderHandler> GetRenderHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  void GetViewRect(CefRefPtr<CefBrowser>, CefRect& rect) override { rect = CefRect(0, 0, 1, 1); }
  void OnPaint(CefRefPtr<CefBrowser>, PaintElementType, const RectList&, const void*, int, int) override {}

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    browser_ = browser;
    liveBrowsers[browser->GetIdentifier()] = browser;
  }

  bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                      bool, bool redirect) override {
    return redirect || !frame->IsMain() || request->GetURL() != kOfflineTranslationPage;
  }

  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString&, const CefString&,
                     WindowOpenDisposition, bool, const CefPopupFeatures&, CefWindowInfo&,
                     CefRefPtr<CefClient>&, CefBrowserSettings&, CefRefPtr<CefDictionaryValue>&, bool*) override {
    return true;
  }

  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int status) override {
    if (!frame->IsMain() || closing_ || request_.empty()) return;
    if (frame->GetURL() != kOfflineTranslationPage || status != 200) {
      Finish(nil);
      return;
    }
    observer_ = browser->GetHost()->AddDevToolsMessageObserver(this);
    auto params = CefDictionaryValue::Create();
    params->SetString("expression", "globalThis.translateOffline(" + std::exchange(request_, {}) + ")");
    params->SetBool("awaitPromise", true);
    params->SetBool("returnByValue", true);
    if (!observer_ || !browser->GetHost()->ExecuteDevToolsMethod(1, "Runtime.evaluate", params)) Finish(nil);
  }

  void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode, const CefString&, const CefString&) override {
    if (frame->IsMain()) Finish(nil);
  }
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int, const CefString&) override { Finish(nil); }

  void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int id, bool success, const void* data, size_t size) override {
    if (id != 1 || closing_) return;
    if (!success || size > 4 * 1024 * 1024) {
      Finish(nil);
      return;
    }
    auto parsed = CefParseJSON(static_cast<const char*>(data), size, JSON_PARSER_RFC);
    auto result = parsed && parsed->GetType() == VTYPE_DICTIONARY ? parsed->GetDictionary() : nullptr;
    auto value = result && !result->HasKey("exceptionDetails") ? result->GetDictionary("result") : nullptr;
    auto output = value ? value->GetValue("value") : nullptr;
    Finish(output && output->GetType() == VTYPE_LIST ? S(CefWriteJSON(output, JSON_WRITER_DEFAULT).ToString()) : nil);
  }

  bool IsClosing() const { return closing_; }

  void Stop() {
    if (closing_) return;
    closing_ = true;
    if (browser_) browser_->GetHost()->CloseBrowser(true);
  }

  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    if (!closing_) Notify(nil);
    closing_ = true;
    observer_ = nullptr;
    browser_ = nullptr;
    offlineTranslationJobs.erase(id_);
    liveBrowsers.erase(browser->GetIdentifier());
    if (quitting && liveBrowsers.empty() && !loopEnding) {
      loopEnding = true;
      contexts.clear();
      CefQuitMessageLoop();
    }
  }

 private:
  void Notify(NSString* output) {
    Emit(@{@"event": @"offline_translation", @"job": S(id_), @"output": output ?: NSNull.null});
  }

  void Finish(NSString* output) {
    if (closing_) return;
    Notify(output);
    Stop();
  }

  const std::string id_;
  std::string request_;
  bool closing_ = false;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> observer_;
  IMPLEMENT_REFCOUNTING(OfflineTranslationJob);
};
}  // namespace

bool TAEngineStartOfflineTranslation(const char* id, const char* paths, const char* request) {
  if (quitting || offlineTranslationJobs.count(id) || std::strlen(request) > 1024 * 1024) return false;
  for (const auto& entry : offlineTranslationJobs)
    if (!entry.second->IsClosing()) return false;
  auto parsed = CefParseJSON(paths, JSON_PARSER_RFC);
  auto cached = parsed && parsed->GetType() == VTYPE_DICTIONARY ? parsed->GetDictionary() : nullptr;
  if (!cached) return false;

  NSString* root = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"OfflineTranslation"];
  OfflineFiles files;
  files.emplace("/", std::make_pair([root stringByAppendingPathComponent:@"index.html"].UTF8String, "text/html"));
  for (NSString* name in @[@"surface.js", @"worker.js", @"bergamot.js", @"fzstd.js"])
    files.emplace("/" + std::string(name.UTF8String),
                  std::make_pair([root stringByAppendingPathComponent:name].UTF8String, "text/javascript"));
  for (const char* name : {"engine", "model", "lex", "vocab", "srcvocab", "trgvocab"}) {
    const auto path = cached->GetString(name).ToString();
    if (!path.empty() && path.front() == '/')
      files.emplace("/" + std::string(name) + ".zst", std::make_pair(path, "application/octet-stream"));
  }
  if (!files.count("/engine.zst") || !files.count("/model.zst") || !files.count("/lex.zst") ||
      !(files.count("/vocab.zst") || (files.count("/srcvocab.zst") && files.count("/trgvocab.zst")))) return false;

  auto context = CefRequestContext::CreateContext(CefRequestContextSettings(), new OfflineTranslationFiles(std::move(files)));
  if (!context) return false;
  CefWindowInfo window;
  window.SetAsWindowless(nullptr);
  CefBrowserSettings settings;
  settings.windowless_frame_rate = 1;
  auto job = CefRefPtr<OfflineTranslationJob>(new OfflineTranslationJob(id, request));
  offlineTranslationJobs.emplace(id, job);
  auto browser = CefBrowserHost::CreateBrowserSync(window, job, kOfflineTranslationPage, settings, nullptr, context);
  if (!browser) offlineTranslationJobs.erase(id);
  return !!browser;
}

void TAEngineCancelOfflineTranslation(const char* id) {
  const auto it = offlineTranslationJobs.find(id);
  if (it != offlineTranslationJobs.end()) {
    auto job = it->second;
    job->Stop();
  }
}
