import Foundation

/// A short-lived, initially hidden web conversation. It shares the sign-in,
/// never the sidebar draft. Temporary mode is proved before every send attempt.
@MainActor struct ChatGPTRewrite {
 let model: BrowserModel
 func run(_ text: String, mode: TextRewriteMode = .style, instruction: String = "", language: String = "русский", status: @MainActor (String) -> Void) async throws -> String {
  let owner = model.profile
  guard let scriptURL = Bundle.main.url(forResource: "chatgpt-temporary", withExtension: "js") else {
   throw BrowserFailure(message: "Не найден модуль временного чата")
  }
  let temporaryScript = try String(contentsOf: scriptURL, encoding: .utf8)
  guard model.engine.features.initiallyHiddenEmbeddedPages, model.extensionsReady,
        !model.isTransitioning, model.miniAppPages["__writer"]?.live != true else {
   throw BrowserFailure(message: "Обработка текста пока недоступна. Повтори через несколько секунд.")
  }
  let tab = BrowserTab(.init(id: "writer-" + UUID().uuidString, url: AppConfiguration.chatGPTURL, title: "", pinned: false))
  tab.live = true
  let instance = tab.instance
  model.miniAppPages["__writer"] = tab
  TAEngineCreate(tab.id, owner, AppConfiguration.chatGPTURL, instance.generation)
  // Keep a real layout for composer/response rendering without showing a tab or
  // a native surface. Ordinary layout() also keeps this reserved page hidden.
  TAEnginePlace(tab.id, 0, 0, 1000, 800, false)
  defer {
   if model.liveInstances.contains(instance), model.closeCoordinator.request(instance, purpose: .tab) { TAEngineClose(instance.id) }
  }
  func validate() throws {
   try Task.checkCancellation()
   guard model.profile == owner, model.liveInstances.contains(instance), !model.isTransitioning,
         let url = URL(string: tab.url), url.scheme == "https", ["chatgpt.com", "www.chatgpt.com"].contains(url.host ?? "") else {
    throw BrowserFailure(message: "Сеанс обработки текста завершён")
   }
  }

  var ready = false
  for _ in 0..<120 {
   try Task.checkCancellation()
   if tab.live {
    try validate()
    let value = try? await model.evaluate("""
    (()=>{const e=document.querySelector('#prompt-textarea,main [contenteditable="true"][data-composer-markdown],main [contenteditable="true"].ProseMirror[role="textbox"]');
      return !!e && !e.disabled && e.getClientRects().length>0;})()
    """, tab: tab.id)
    if value as? Bool == true { ready = true; break }
   }
   try await Task.sleep(for: .milliseconds(500))
  }
  guard ready else { throw BrowserFailure(message: "Войди в ChatGPT через боковую панель и повтори правку") }
  try validate()
  guard (try await model.evaluate(temporaryScript, tab: tab.id) as? [String: Any])?["active"] as? Bool == true else {
   throw BrowserFailure(message: "Временный чат ChatGPT не включён. Текст не отправлен.")
  }
  let count = try await model.evaluate("""
  (()=>{const e=document.querySelector('#prompt-textarea,main [contenteditable="true"][data-composer-markdown],main [contenteditable="true"].ProseMirror[role="textbox"]');
    if(!e || (e.value ?? e.innerText ?? '').trim())return null;
    e.focus();const modern=document.querySelectorAll('main [data-conversation-role="assistant"]');
    return modern.length || document.querySelectorAll('[data-message-author-role="assistant"]').length;})()
  """, tab: tab.id)
  guard let count = count as? Int else { throw BrowserFailure(message: "В ChatGPT уже есть черновик. Его текст сохранён; открой новый чат и повтори.") }
  let prompt = mode.prompt(text, instruction: instruction, language: language)
  status("Отправляю текст в ChatGPT…")
  _ = try await model.devtools(tab.id, "Input.insertText", ["text": prompt])
  try validate()
  var sent = false
  for _ in 0..<50 {
   try validate()
   guard (try await model.evaluate(temporaryScript, tab: tab.id) as? [String: Any])?["active"] as? Bool == true else {
    throw BrowserFailure(message: "Временный режим ChatGPT отключился. Черновик не отправлен.")
   }
   sent = try await model.evaluate("""
   (()=>{const b=document.querySelector('button[data-testid="send-button"],button[aria-label="Send prompt"],button[aria-label="Send message"],button[aria-label="Отправить сообщение"],form button[aria-label="Отправить"],form button[aria-label="Send"]');
     if(!b || b.disabled || b.getAttribute('aria-disabled')==='true')return false;b.click();return true;})()
   """, tab: tab.id, userGesture: true) as? Bool == true
   if sent { break }
   // React may publish the new composer value after the native insert RPC
   // finishes. Wait for its enabled send control instead of losing the draft.
   try await Task.sleep(for: .milliseconds(100))
  }
  guard sent else { throw BrowserFailure(message: "ChatGPT не принял отправку. Исходный текст сохранён.") }
  status("ChatGPT улучшает текст…")
  var previous = "", stable = 0
  for _ in 0..<300 {
   try await Task.sleep(for: .milliseconds(500)); try validate()
   guard let result = try? await model.evaluate("""
   (()=>{const modern=[...document.querySelectorAll('main [data-conversation-role="assistant"]')]
       .map(h=>h.parentElement.querySelector('[data-response-body]')).filter(Boolean);
     const messages=modern.length ? modern : [...document.querySelectorAll('[data-message-author-role="assistant"]')];
     const e=messages.at(-1), body=e?.querySelector('[data-markdown-text-style="assistant-message"],.markdown') ?? e;
     const stop=document.querySelector('button[data-testid="stop-button"],form button[aria-label^="Stop"],form button[aria-label^="Остановить"]');
     const turn=e?.closest('[data-talvt-turn-state]'), state=turn?.getAttribute('data-talvt-turn-state');
     return {count:messages.length,text:body?.innerText ?? '',busy:!!stop || !!e?.closest('[data-is-streaming="true"]') || !!state && state!=='complete'};})()
   """, tab: tab.id) as? [String: Any] else { continue }
   let output = (result["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
   guard (result["count"] as? Int ?? 0) > count, !output.isEmpty else { continue }
   stable = output == previous && result["busy"] as? Bool != true ? stable + 1 : 0
   previous = output
   if stable >= 6 {
    guard output.count <= 30000 else { throw BrowserFailure(message: "Ответ ChatGPT слишком длинный. Попробуй выделить меньше текста.") }
    return output
   }
  }
  throw BrowserFailure(message: "ChatGPT долго отвечает. Повтори запрос; исходный текст не заменён.")
 }
}
