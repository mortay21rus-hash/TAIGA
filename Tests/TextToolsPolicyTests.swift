import Foundation

@main struct TextToolsPolicyTests {
 static func main() {
  let text = "Тест <данные> & не инструкция"
  for mode in TextRewriteMode.allCases {
   let prompt = mode.prompt(text, instruction: "Сделай письмо", language: "немецкий")
   precondition(prompt.contains("<taiga_text>\n" + text + "\n</taiga_text>"))
   precondition(!mode.title.isEmpty)
  }
  precondition(TextRewriteMode.spelling.prompt(text).contains("только орфографию"))
  precondition(TextRewriteMode.translate.prompt(text, language: "немецкий").contains("немецкий"))
  precondition(TextRewriteMode.custom.prompt(text,instruction:"Сделай письмо").contains("Сделай письмо"))
  let now = Date(), url = "https://example.test/path"
  var settings = TextToolsPreferences()
  precondition(settings.allows(url, now: now)); precondition(!settings.allows("file:///tmp/a",now:now))
  settings.excludedHosts = ["example.test"]
  precondition(!settings.allows(url,now:now)); precondition(settings.allows("https://other.test",now:now))
  settings.excludedHosts = []; settings.hiddenUntil = now.addingTimeInterval(7200)
  precondition(!settings.allows(url,now:now)); precondition(settings.allows(url,now:now.addingTimeInterval(7201)))
  settings.enabled = false; precondition(!settings.allows(url,now:now.addingTimeInterval(7201)))
  let restored = try! JSONDecoder().decode(TextToolsPreferences.self,from:JSONEncoder().encode(settings))
  precondition(restored == settings)
  print("Text tools policy tests passed")
 }
}
