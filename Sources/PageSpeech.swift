import AVFoundation
import Foundation
import NaturalLanguage
import Observation

@MainActor @Observable final class PageSpeechController: NSObject, AVSpeechSynthesizerDelegate {
 @ObservationIgnored private weak var model: BrowserModel?
 @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
 @ObservationIgnored private var utteranceID: ObjectIdentifier?
 @ObservationIgnored private var request = UUID()
 @ObservationIgnored private var source: BrowserInstance?
 @ObservationIgnored private var address = ""
 @ObservationIgnored private var text = ""
 @ObservationIgnored private var voice: AVSpeechSynthesisVoice?
 enum State: String { case idle, preparing, ready, speaking, paused, finished, failed }
 var state: State = .idle
 var title = ""
 var language = ""
 var voiceName = ""
 var error = ""
 var progress = 0.0
 var rate = 1.0
 var sourceID: String? { source?.id }
 var hasText: Bool { !text.isEmpty }
 var playing: Bool { state == .speaking || state == .paused }
 var status: [String: Any] { ["state": state.rawValue, "title": title, "language": language, "voice": voiceName, "characters": text.count, "progress": progress, "rate": rate, "error": error] }
 init(model: BrowserModel) { self.model = model }

 func prepare() async throws {
  guard let model, model.canUsePageTools, let tab = model.current else { throw BrowserFailure(message: "Сначала открой страницу с текстом") }
  if source == tab.instance, address == tab.url, playing { return }
  stop(); let job = UUID(); request = job
  let instance = tab.instance, url = tab.url, profile = model.profile
  source = instance; address = url; state = .preparing
  do {
   let content = try await model.pageSpeechText(instance)
   try Task.checkCancellation()
   guard request == job, model.profile == profile, model.current?.instance == instance, model.current?.url == url else { throw CancellationError() }
   text = content.text; title = content.title
   let recognizer = NLLanguageRecognizer(); recognizer.processString(String(text.prefix(8000)))
   language = recognizer.dominantLanguage?.rawValue ?? content.language
   voice = AVSpeechSynthesisVoice(language: language.isEmpty ? nil : language)
   guard let voice else { throw BrowserFailure(message: "В macOS нет доступного голоса для этого языка") }
   voiceName = voice.name; state = .ready
  } catch {
   if request == job { state = error is CancellationError ? .idle : .failed; self.error = error is CancellationError ? "" : error.localizedDescription; text = "" }
   throw error
  }
 }
 func start() throws {
  guard let model, !text.isEmpty, let source, model.current?.instance == source, model.current?.url == address,
        !model.isTransitioning, !model.closing, !playing else { throw BrowserFailure(message: "Подготовь текст текущей страницы") }
  let utterance = AVSpeechUtterance(string: text)
  utterance.voice = voice; utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
  utterance.prefersAssistiveTechnologySettings = true
  utteranceID = ObjectIdentifier(utterance); progress = 0; state = .speaking; error = ""
  let engine = AVSpeechSynthesizer(); engine.delegate = self; synthesizer = engine
  engine.speak(utterance)
 }
 func pause() { if state == .speaking, synthesizer?.pauseSpeaking(at: .word) == true { state = .paused } }
 func resume() { if state == .paused, synthesizer?.continueSpeaking() == true { state = .speaking } }
 func stop() {
  request = UUID(); let active = utteranceID != nil
  utteranceID = nil
  if active { synthesizer?.stopSpeaking(at: .immediate) }
  synthesizer = nil
  source = nil; address = ""; text = ""; title = ""; language = ""; voiceName = ""; voice = nil
  progress = 0; state = .idle; error = ""
 }
 nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
  let id = ObjectIdentifier(utterance)
  Task { @MainActor [weak self] in guard let self, utteranceID == id else { return }; utteranceID = nil; self.synthesizer = nil; progress = 1; state = .finished }
 }
 nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
  let id = ObjectIdentifier(utterance)
  Task { @MainActor [weak self] in guard let self, utteranceID == id else { return }; utteranceID = nil; self.synthesizer = nil; state = .ready }
 }
 nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
  let id = ObjectIdentifier(utterance), end = NSMaxRange(range)
  Task { @MainActor [weak self] in guard let self, utteranceID == id else { return }; progress = min(1, Double(end) / Double(max(1, text.utf16.count))) }
 }
}

struct PageSpeechText: Sendable { let text: String; let title: String; let language: String }

extension BrowserModel {
 func pageSpeechText(_ instance: BrowserInstance) async throws -> PageSpeechText {
  guard liveInstances.contains(instance), let library = Bundle.main.url(forResource: "readability", withExtension: "js") else { throw BrowserFailure(message: "Текст страницы недоступен") }
  let tree = try await devtools(instance.id, "Page.getFrameTree")
  guard let frame = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any], let id = frame["id"] as? String else { throw BrowserFailure(message: "Страница ещё не готова") }
  let world = try await devtools(instance.id, "Page.createIsolatedWorld", ["frameId": id, "worldName": "TAIGA Speech"])
  guard let context = world["executionContextId"] as? Int else { throw BrowserFailure(message: "Текст страницы недоступен") }
  let script = "(() => {\n" + (try String(contentsOf: library, encoding: .utf8)) + "\n" + """
   const selection = window.getSelection();
   const anchor = selection?.anchorNode?.nodeType === 1 ? selection.anchorNode : selection?.anchorNode?.parentElement;
   const selected = !anchor?.isContentEditable && !anchor?.closest('input,textarea') ? selection?.toString().trim() : '';
   let text = selected, title = document.title;
   if (!text) {
    const copy = document.cloneNode(true);
    copy.querySelectorAll('input,textarea,form,[contenteditable],script,style,noscript,[hidden],[aria-hidden="true"],nav,aside,footer').forEach(e => e.remove());
    const article = new Readability(copy).parse();
    text = article?.textContent || copy.querySelector('main,article,[role="main"]')?.textContent || '';
    title = article?.title || title;
   }
   return {text: (text || '').trim().slice(0, 80000), title: title || '', language: document.documentElement.lang || ''};
   })()
   """
  guard let value = try await evaluate(script, tab: instance.id, contextID: context) as? [String: Any],
        let text = value["text"] as? String, text.count >= 2 else { throw BrowserFailure(message: "На странице нет текста для озвучивания. Можно выделить нужный фрагмент.") }
  return .init(text: text, title: value["title"] as? String ?? "", language: value["language"] as? String ?? "")
 }
}
