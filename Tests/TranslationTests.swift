import Foundation
@main struct TranslationTests {
 static func main() {
  func check(_ result: @autoclosure () -> Bool, _ name: String) { precondition(result(), name); print("PASS \(name)") }
  let instance = BrowserInstance(id: "tab", generation: "one")
  let intent = TranslationIntent(instance: instance, profile: "personal", url: "https://example.test/article")
  check(intent.matches(intent, instance: instance, profile: "personal", url: intent.url), "translation result applies to its current request and document")
  let newer = TranslationIntent(instance: instance, profile: "personal", url: intent.url)
  check(!intent.matches(newer, instance: instance, profile: "personal", url: intent.url), "same-URL reload cannot accept a previous translation request")
  check(!intent.matches(nil, instance: instance, profile: "personal", url: intent.url), "cancelled translation cannot apply late results")
  check(!intent.matches(intent, instance: .init(id: "tab", generation: "two"), profile: "personal", url: intent.url), "recreated native browser rejects an old translation result")
  check(!intent.matches(intent, instance: instance, profile: "agent", url: intent.url), "translation results cannot cross browser profiles")
  check(!intent.matches(intent, instance: instance, profile: "personal", url: intent.url + "?next"), "navigation cancels a translation prepared for another URL")
  let russian = "Вечером жители города возвращаются домой после долгого рабочего дня, готовят ужин и обсуждают последние новости."
  let english = "The small mountain river flows through a beautiful forest and reaches the old village at sunset."
  let french = "Le village est entouré par une grande forêt où les habitants se promènent chaque dimanche."
  let georgian = "საქართველო უძველესი ქვეყანაა, რომელსაც მდიდარი ისტორია და უნიკალური კულტურა აქვს."
  let blocks = (0..<8).map { TranslationText(id: String($0), text: russian) } + [
   .init(id: "ka", text: georgian, language: "ka"),
   .init(id: "en", text: english),
   .init(id: "fr", text: french),
   .init(id: "label", text: "Forest", language: "en-US")
  ]
  check(PageTranslationLanguages.resolve(blocks, documentLanguage: "ru-RU").suffix(4) == ["ka", "en", "fr", "en"],
        "bilingual paragraphs and explicitly tagged labels keep their own source languages")
  check(PageTranslationLanguages.resolve([.init(id: "label", text: "OK")], documentLanguage: "ru-RU") == ["ru"],
        "ambiguous short labels fall back to the declared document language")
  let tags = ["iw-IL", "in-ID", "fil-PH", "tl", "zh-CN", "zh-TW", "pt-BR", "no"]
  let expected: [String?] = ["he", "id", "tl", "tl", "zh-Hans", "zh-Hant", "pt", "nb"]
  let labels = tags.map { TranslationText(id: $0, text: "OK", language: $0) }
  check(PageTranslationLanguages.resolve(labels, documentLanguage: nil) == expected,
        "language aliases use the translation pack while Chinese scripts stay distinct")
  check(PageTranslationLanguages.resolve([.init(id: "label", text: "OK")], documentLanguage: "iw-IL") == ["he"],
        "short text inherits the canonical language from the document")
  let belarusian = "Музей зачынены ў панядзелак. Квіток каштуе 12 еўра."
  let afrikaans = "Die museum is op Maandae gesluit en toegang is gratis vir kinders."
  check(PageTranslationLanguages.resolve([.init(id: "be", text: belarusian), .init(id: "en", text: english)], documentLanguage: "be-BY") == ["be", "en"],
        "a declared Belarusian document keeps its language and still detects untagged English")
  check(PageTranslationLanguages.resolve([.init(id: "af", text: afrikaans), .init(id: "nl", text: "Toegang", language: "nl")], documentLanguage: "af-ZA") == ["af", "nl"],
        "a declared Afrikaans paragraph uses its own language and explicit block tags still take precedence")
  check(PageTranslationLanguages.resolve([.init(id: "fr", text: french)], documentLanguage: "en") == ["fr"],
        "recognition still finds untagged French with a supported English document declaration")
  let pageWithWrongLanguage: [TranslationText] = [
   .init(id: "be", text: belarusian),
   .init(id: "en", text: english, language: "en"),
   .init(id: "ru", text: russian, language: "ru")
  ]
  check(PageTranslationLanguages.resolve(pageWithWrongLanguage, documentLanguage: "kk", sourceOverride: "be-BY") == ["be", "en", "ru"],
        "a manual source corrects the page language while keeping explicit paragraph languages")
  check(OfflineTranslationText.modelInput("Një biletë kushton 12 euro.", language: "sq") == "Një biletë kushton 12 €.",
        "the Albanian model receives an explicit euro symbol without changing the amount")
  check(OfflineTranslationText.modelInput("입장권은 12유로입니다.", language: "ko") == "입장권은 12 유로입니다.",
        "the Korean model receives a separate price and currency token")
  check(OfflineTranslationText.modelInput("12 Eurovision", language: "sq") == "12 Eurovision",
        "currency preparation leaves unrelated words beginning with euro alone")
  check(OfflineTranslationText.preservesValues("12 euro", "€12") &&
        OfflineTranslationText.preservesValues("EUR 12", "12 евро") &&
        OfflineTranslationText.preservesValues("12유로입니다", "12 euros"),
        "euro prices may use the target language or symbol placement")
  check(!OfflineTranslationText.preservesValues("12 euro", "12 долларов") &&
        !OfflineTranslationText.preservesValues("12 euro", "12") &&
        !OfflineTranslationText.preservesValues("12 euro", "14 евро"),
        "offline translation refuses to change or drop a euro price")
  check(!OfflineTranslationText.preservesValues("12 euro and 12 dollars", "12 долларов и 12 евро"),
        "the currency belongs to the same numeric token even when amounts repeat")
  check(OfflineTranslationText.preservesValues("−12 EUR", "-€12") &&
        !OfflineTranslationText.preservesValues("−12 EUR", "12 евро"),
        "euro amounts retain the minus sign in either supported position")
  check(OfflineTranslationText.preservesValues("Order 1042 costs 30 shekels", "Заказ 1042 стоит 30 шекелей") &&
        !OfflineTranslationText.preservesValues("Order 1042", "Заказ 1041"),
        "numeric preservation stays in effect outside euro prices")
 }
}
