import Foundation
@main struct ExtensionTargetTests {
 static func main() {
  func check(_ value: Bool, _ name: String) { precondition(value, name); print("PASS \(name)") }
  let correct = ExtensionActionTarget(id: "correct", url: "https://example.test/", context: "work", active: true, window: 2)
  var other = correct; other.id = "other"; other.window = 1
  check(ExtensionTargetSelection.choose(pageURL: correct.url, context: "work", window: 2, candidates: [other, correct]) == "correct", "duplicate URLs in different Chrome windows cannot redirect an extension action")
  other.window = 2; other.context = "personal"
  check(ExtensionTargetSelection.choose(pageURL: correct.url, context: "work", window: 2, candidates: [other, correct]) == "correct", "extension action targets stay in the selected page's browser context")
  other.context = "work"; other.active = false
  check(ExtensionTargetSelection.choose(pageURL: correct.url, context: "work", window: 2, candidates: [other, correct]) == "correct", "inactive Chrome tabs sharing a window cannot receive the current action")
  other.active = true
  check(ExtensionTargetSelection.choose(pageURL: correct.url, context: "work", window: 2, candidates: [other, correct]) == nil, "ambiguous protocol targets fail closed")
  check(ExtensionTargetSelection.choose(pageURL: "https://new.test/", context: "work", window: 2, candidates: [correct]) == nil, "navigation invalidates an old page-to-tab target mapping")
 }
}
