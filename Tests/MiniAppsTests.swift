import Foundation
@main struct MiniAppsTests {
 static func main() throws {
  func check(_ value: @autoclosure () -> Bool, _ name: String) { precondition(value(), name); print("PASS \(name)") }
  func rejected(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }
  let initial = MiniAppLibrary.defaults
  check(initial.apps.map(\.id) == ["telegram", "max", "yandex-mail"], "rail starts with the three user-selected sites")
  let legacy = try JSONDecoder().decode(MiniAppLibrary.self, from: Data(#"{"version":1,"showRail":false,"preferVoice":false,"apps":[{"id":"legacy","title":"Site","url":"https://example.test/"}]}"#.utf8))
  check(!legacy.showRail && !legacy.preferVoice && legacy.chatWidth == 400 && legacy.apps[0].width == 400, "adding panel widths preserves existing catalog choices and defaults missing widths")
  check(legacy.assistant.id == "chatgpt", "legacy catalogs keep ChatGPT as the selected text assistant")
  let presets = legacy.assistantPresets
  check(presets.map(\.id) == ["chatgpt", "assistant:alice", "assistant:gigachat", "assistant:grok", "assistant:claude", "assistant:qwen", "assistant:kimi"],
        "every preset has its own stable selection")
  check(Set(presets.compactMap { URL(string: $0.url)?.host }).count == presets.count, "presets have distinct websites")
  let alice = try legacy.selectingAssistant("assistant:alice")
  check(alice.assistant.title == "Алиса AI" && alice.apps == legacy.apps, "selecting a preset leaves the regular catalog intact")
  check(rejected { _ = try legacy.selectingAssistant("missing") }, "unknown assistant selection is rejected")
  let custom = try alice.addingAssistant(title: "Мой чат", url: "example.test/chat")
  check(custom.assistant == custom.apps.last && custom.assistant.url == "https://example.test/chat", "custom chat is stored and selected together")
  check(custom.removing(custom.assistant.id).assistant.id == "chatgpt", "removing the selected custom assistant falls back to ChatGPT")
  let added = try initial.adding(title: "Мой сайт", url: "example.test/mobile")
  check(added.apps.last?.url == "https://example.test/mobile", "custom websites normalize a missing HTTPS scheme")
  for url in ["javascript:alert(1)", "file:///tmp/a", "chrome://settings", "https://user:secret@example.test", "https://", "https://exa mple.test"] {
   check(rejected { _ = try initial.adding(title: "Site", url: url) }, "unsafe or invalid mini-app URL is rejected")
  }
  var duplicate = initial; duplicate.apps.append(initial.apps[0])
  check(rejected { try duplicate.validate() }, "duplicate mini-app identities cannot alias live pages")
  var oversized = initial; oversized.apps = (0..<17).map { .init(id: "site-\($0)", title: "Site", url: "https://example.test/") }
  check(rejected { try oversized.validate() }, "mini-app catalog has a bounded website count")
  var invalidWidth = initial; invalidWidth.apps[0].width = .infinity
  check(rejected { try invalidWidth.validate() }, "nonfinite panel dimensions cannot enter the catalog")
  let moved = try initial.moving("telegram", by: 1)
  check(moved.apps.map(\.id) == ["max", "telegram", "yandex-mail"], "reordering retains site identity and content")
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("taiga-miniapps-" + UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let personal = root.appendingPathComponent("miniapps-personal.json"), agent = root.appendingPathComponent("miniapps-agent.json")
  try MiniAppStore.save(custom, to: personal)
  let restored = try MiniAppStore.load(personal), agentValue = try MiniAppStore.load(agent)
  check(restored == custom, "selected custom assistant and rail preferences survive storage reload")
  check(agentValue == initial, "missing agent catalog does not inherit personal sites")
  let mode = try FileManager.default.attributesOfItem(atPath: personal.path)[.posixPermissions] as? NSNumber
  check(mode?.intValue == 0o600, "mini-app catalog is private to the local user")
  let invalid = Data("{broken".utf8); try invalid.write(to: personal)
  check(rejected { _ = try MiniAppStore.load(personal) }, "corrupt catalog reports failure rather than a successful empty list")
  let unchanged = try Data(contentsOf: personal)
  check(unchanged == invalid, "reading a corrupt catalog never overwrites it")
 }
}
