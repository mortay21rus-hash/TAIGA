import Foundation
import NaturalLanguage

struct TranslationIntent: Equatable, Sendable {
 let id = UUID().uuidString
 let instance: BrowserInstance
 let profile: String
 let url: String
 func matches(_ current: TranslationIntent?, instance: BrowserInstance, profile: String, url: String) -> Bool {
  current?.id == id && self.instance == instance && self.profile == profile && self.url == url
 }
}
struct TranslationText: Codable, Sendable {
 let id: String
 let text: String
 var language: String? = nil
}
enum PageTranslationLanguages {
 static func translationSource(_ tag: String) -> String? {
  guard let language = canonical(tag), language != "ru" else { return nil }
  return language
 }

 static func resolve(_ nodes: [TranslationText], documentLanguage: String?, sourceOverride: String? = nil) -> [String?] {
  if let source = sourceOverride.flatMap(translationSource) {
   return nodes.map { canonical($0.language) ?? source }
  }
  let recognizer = NLLanguageRecognizer()
  func detect(_ text: String, confidence: Double) -> String? {
   recognizer.reset()
   recognizer.processString(String(text.prefix(512)))
   guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= confidence else { return nil }
   return canonical(best.key.rawValue)
  }
  let declared = canonical(documentLanguage)
  let declaredScript = declared == nil ? nil : documentLanguage.flatMap {
   Locale.Language(identifier: Locale.canonicalLanguageIdentifier(from: $0)).script?.identifier
  }
  let fallback = declared ?? detect(nodes.prefix(30).map(\.text).joined(separator: " "), confidence: 0.5)
  var canRecognizeDeclared: Bool?
  func keepDeclaration(over guess: String, text: String) -> Bool {
   // For languages below the recognizer's coverage, a high-confidence guess
   // can name a related language in the same script. Keep the document's
   // declaration in that case and still recognize other scripts on the page.
   guard let declared, let declaredScript, guess != declared,
         Locale.Language(identifier: guess).script?.identifier == declaredScript else { return false }
   if let canRecognizeDeclared { return !canRecognizeDeclared }
   let probe = NLLanguageRecognizer()
   probe.languageConstraints = [NLLanguage(rawValue: declared)]
   probe.processString(String(text.prefix(512)))
   let recognized = canonical(probe.dominantLanguage?.rawValue) == declared
   canRecognizeDeclared = recognized
   return !recognized
  }
  return nodes.map { node in
   if let language = canonical(node.language) { return language }
   if node.text.utf16.count >= 24, let language = detect(node.text, confidence: 0.8),
      !keepDeclaration(over: language, text: node.text) { return language }
   return fallback
  }
 }
 private static func canonical(_ tag: String?) -> String? {
  guard let tag, tag.utf8.count <= 35 else { return nil }
  let language = Locale.Language(identifier: Locale.canonicalLanguageIdentifier(from: tag))
  guard let code = language.languageCode?.identifier.lowercased(),
        (2...3).contains(code.utf8.count), code.utf8.allSatisfy({ (97...122).contains($0) }),
        !["und", "mul", "zxx"].contains(code) else { return nil }
  if code == "zh", let script = language.script?.identifier { return "\(code)-\(script)" }
  // The bundled Filipino model is indexed under the Tagalog code.
  return code == "fil" ? "tl" : code
 }
}

enum OfflineTranslationText {
 private static let amount = #"\p{Nd}+(?:[.,\u00a0\u202f]\p{Nd}+)*"#
 private static let signedAmount = #"[−-]?\#(amount)"#
 private static let euroWord = #"(?i:eur|euros?|евро)(?![\p{L}\p{M}\p{Nd}])"#
 private static let koreanEuro = #"유로(?=$|[^\p{L}\p{M}\p{Nd}]|입니다|이다|예요|였다|였습니다|이에요|인|를|에|로|가|는|씩)"#
 private static let numberPattern = try? NSRegularExpression(pattern: amount)
 private static let euroPattern = try? NSRegularExpression(pattern:
  #"[−-]?(?:€|(?<![\p{L}\p{M}])\#(euroWord))\h*(\#(signedAmount))|(\#(signedAmount))\h*(?:€(?!\h*\p{Nd})|\#(euroWord)|\#(koreanEuro))"#)
 private static let albanianPrice = try? NSRegularExpression(pattern: #"(\#(amount))\h+(?i:euros?)(?![\p{L}\p{M}\p{Nd}])"#)
 private static let koreanPrice = try? NSRegularExpression(pattern: #"(\#(amount))(?=\#(koreanEuro))"#)

 static func modelInput(_ text: String, language: String) -> String {
  switch language {
  case "sq":
   return albanianPrice?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1 €") ?? text
  case "ko":
   return koreanPrice?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1 ") ?? text
  default:
   return text
  }
 }

 private struct EuroPrice: Equatable {
  let numberIndex: Int
  let negative: Bool
 }

 static func preservesValues(_ source: String, _ target: String) -> Bool {
  guard let numberPattern, let euroPattern, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
  func matches(_ pattern: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
   pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
  }
  func numbers(_ values: [NSTextCheckingResult], in text: String) -> [String] {
   values.compactMap { Range($0.range, in: text).map { String(text[$0]) } }
  }
  func euroPrices(_ values: [NSTextCheckingResult], in text: String) -> [EuroPrice] {
   let indices = Dictionary(uniqueKeysWithValues: values.enumerated().map { ($0.element.range.location, $0.offset) })
   return matches(euroPattern, in: text).compactMap { match in
    let amount = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
    guard let amountRange = Range(amount, in: text), let priceRange = Range(match.range, in: text) else { return nil }
    let signed = text[amountRange].first == "−" || text[amountRange].first == "-"
    guard let index = indices[amount.location + (signed ? 1 : 0)] else { return nil }
    let price = text[priceRange]
    return EuroPrice(numberIndex: index, negative: signed || price.first == "−" || price.first == "-")
   }
  }
  let original = matches(numberPattern, in: source), translated = matches(numberPattern, in: target)
  guard numbers(original, in: source) == numbers(translated, in: target) else { return false }
  let prices = euroPrices(original, in: source)
  return prices.isEmpty || prices == euroPrices(translated, in: target)
 }
}

struct TranslationFrameContext: Equatable, Sendable {
 let frameID: String
 let contextID: Int
 let sessionID: String?
 var isMainFrame = false
}
enum PageTranslationRoute: Sendable {
 case apple, offline, offlineThenApple
}
enum PageTranslationSystemState {
 case ready, unavailable, waitingForRetry
}
struct PageTranslationWork: Sendable {
 let intent: TranslationIntent
 let context: TranslationFrameContext
 let token: String
 let source: String
 let route: PageTranslationRoute
 let nodes: [TranslationText]
 let moreLanguages: Bool
}
