import Foundation
@main struct CoreTests {
 static func main() throws {
  func check(_ condition: Bool, _ name: String) { if !condition { fatalError(name) }; print("PASS \(name)") }
  check(BrowserAddress.resolve("пример.рф").scheme == "https", "unicode host is a URL")
  check(BrowserAddress.resolve("погода завтра").host == "yandex.ru", "words become Yandex search")
  check(BrowserAddress.resolve("localhost:8080").scheme == "http", "localhost uses HTTP")
  check(BrowserAddress.resolve("taiga://history/?q=example").absoluteString == "chrome://history/?q=example" && BrowserAddress.internalDisplayURL("chrome://settings/content/camera") == "taiga://settings/content/camera", "TAIGA internal routes preserve paths and queries")
  check(BrowserAddress.internalDisplayURL("chrome://history@foreign.test/") == nil && BrowserAddress.internalDisplayURL("https://history/") == nil, "internal appearance aliases cannot capture external origins")
  let query = "a&b=с + #?"
  let search = BrowserAddress.searchURL(template: "https://search.example/?q={searchTerms}&encoding={inputEncoding}&optional={unknown?}", query: query)!
  check(URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == query && search.query?.contains("encoding=UTF-8") == true, "search templates preserve query punctuation and unicode without injecting parameters")
  check(BrowserAddress.searchURL(template: "javascript:{searchTerms}", query: "x") == nil && BrowserAddress.resolve("погода завтра", searchEngine: "duckduckgo").host == "duckduckgo.com", "search providers only resolve to HTTP sites")
  check(BrowserAddress.canonicalTabURL("chrome://newtab/") == "taiga://newtab", "an imported Chrome new-tab bookmark opens the native TAIGA home")
  check(BrowserAddress.canonicalTabURL("CHROME://NEWTAB/") == "taiga://newtab", "internal new-tab aliases are case insensitive")
  check(BrowserAddress.canonicalTabURL("https://newtab/") == "https://newtab/" && BrowserAddress.canonicalTabURL("chrome://extensions/") == "chrome://extensions/" && BrowserAddress.canonicalTabURL("chrome://newtab/custom") == "chrome://newtab/custom", "native home mapping cannot swallow regular sites or other internal pages")
  let managerDetails = "/?id=abcdefghijklmnopabcdefghijklmnop"
  check(BrowserAddress.resolve("taiga://extensions" + managerDetails).absoluteString == "chrome://extensions" + managerDetails, "TAIGA manager details resolve to the privileged internal page")
  check(BrowserAddress.extensionManagerDisplayURL("chrome://extensions/shortcuts") == "taiga://extensions/shortcuts", "manager shortcut routes keep their visible path")
  check(BrowserAddress.canonicalTabURL("taiga://extensions/shortcuts") == "chrome://extensions/shortcuts", "new or restored manager tabs use the engine URL")
  check(BrowserAddress.extensionManagerDisplayURL("https://extensions/") == nil && BrowserAddress.resolve("taiga://extensions@other/").host == "yandex.ru", "manager aliases cannot remap other origins")
  let roomy = TabStrip(width: 1360, count: 6)
  check(roomy.visibleHeight == 36 && roomy.layout(pinned: 0, mode: .compact).tabWidth == 154, "both modes start with full-size tabs")
  let crowded = TabStrip(width: 900, count: 15)
  let squeezed = crowded.layout(pinned: 2, mode: .expand)
  check(squeezed.height == 36 && (34..<154).contains(squeezed.tabWidth) && squeezed.frames.prefix(3).allSatisfy { $0.width == 34 }, "shrink only ordinary tabs before wrapping")
  check(squeezed.frames == crowded.layout(pinned: 2, mode: .compact).frames, "mode has no effect on a single row")
  let exact = TabStrip(width: 926, count: 20).layout(pinned: 0, mode: .expand)
  check(exact.height == 36 && exact.tabWidth == 34 && exact.frames.last!.x + 28 == 918, "last icon and plus button fit at the exact threshold")
  let overflow = TabStrip(width: 925.5, count: 20)
  let expanded = overflow.layout(pinned: 2, mode: .expand)
  let compact = overflow.layout(pinned: 2, mode: .compact)
  check(expanded.height == 68 && expanded.tabWidth >= 70 && expanded.frames.dropFirst(3).dropLast().allSatisfy { $0.width == expanded.tabWidth }, "half a point below the threshold re-expands both rows evenly")
  check(compact.height == 68 && compact.frames.dropLast().allSatisfy { $0.width == 34 } && compact.frames.last!.width == 28, "icon mode keeps even the last tab compact")
  check(compact.frames.contains { $0.y == 36 && $0.x == 8 }, "two non-scrolling rows use the full second row")
  for width in [90.0, 760, 900, 925.5, 1360, 1920] {
   for count in 0...125 {
    let strip = TabStrip(width: width, count: count)
    let minimum = strip.layout(pinned: 0, mode: .compact)
    for pinned in Set([0, 1, count / 2, count]) where pinned <= count {
     let layout = strip.layout(pinned: pinned, mode: .expand)
     let frames = layout.frames
     precondition(layout.height == minimum.height && min(layout.height, 68) == strip.visibleHeight)
     precondition(frames.count == count + 2 && frames[0].y == 4 && frames[count].y == frames[count + 1].y)
     for (i, frame) in frames.enumerated() {
      precondition(frame.x >= (layout.height > 68 && width >= 760 ? 92 : 8) && frame.x + frame.width <= width - 8)
      precondition(i > pinned || frame.width == 34)
      if i > 0 && frame.y == frames[i - 1].y { precondition(frame.x >= frames[i - 1].x + frames[i - 1].width + 4) }
     }
    }
   }
  }
  check(TabStrip(width: 900, count: 100).layout(pinned: 4, mode: .compact).height > 68, "scrolling rows stay clear of window controls and expansion never costs another row")
  let tab = SavedTab(id: "test", url: "https://example.com", title: "Example", pinned: true)
  let session = SavedSession(tabs: [tab], selected: "test")
  let decoded = try JSONDecoder().decode(SavedSession.self, from: JSONEncoder().encode(session))
  let withIcon = SavedTab(id: "icon", url: "https://example.test", title: "Icon", pinned: true, favicon: Data([1, 2, 3]))
  check(try JSONDecoder().decode(SavedTab.self, from: JSONEncoder().encode(withIcon)).favicon == Data([1, 2, 3]), "restored tabs keep their cached favicon without making a startup request")
  let oldTab = try JSONDecoder().decode(SavedTab.self, from: Data("{\"id\":\"old\",\"url\":\"https://example.test\",\"title\":\"Old\",\"pinned\":false}".utf8))
  check(oldTab.favicon == nil, "existing sessions remain readable without a favicon field")
  check(decoded == session, "session roundtrip retains selected tab and pins")
  let group = BrowserTabGroup(title: "Работа", color: "green")
  let grouped = SavedSession(tabs: [SavedTab(id: "grouped", url: "https://example.test", title: "Article", pinned: false, groupID: group.id, muted: true)], selected: "grouped", groups: [group], activeGroup: group.id)
  check(try JSONDecoder().decode(SavedSession.self, from: JSONEncoder().encode(grouped)) == grouped, "groups, active workspace and muted tabs survive a session roundtrip")
  let legacySession = try JSONDecoder().decode(SavedSession.self, from: Data("{\"tabs\":[{\"id\":\"old\",\"url\":\"https://example.test\",\"title\":\"Old\",\"pinned\":false}],\"selected\":\"old\"}".utf8))
  check(legacySession.groups == nil && legacySession.activeGroup == nil && legacySession.tabs[0].groupID == nil && legacySession.tabs[0].muted == nil, "existing sessions remain readable without groups and sound settings")
  check(!SleepPolicy.canSleep(active: false, pinned: false, audible: false, loading: false, protected: true), "unsaved input prevents unloading")
  check(!SleepPolicy.canSleep(active: false, pinned: false, audible: true, loading: false, protected: false), "audible tabs stay awake")
  check(SleepPolicy.canSleep(active: false, pinned: false, audible: false, loading: false, protected: false), "idle plain page is eligible")
 }
}
