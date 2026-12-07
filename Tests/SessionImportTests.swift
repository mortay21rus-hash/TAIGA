import Foundation

@main struct SessionImportTests {
 static func check(_ ok: Bool, _ name: String) { precondition(ok, name); print("PASS \(name)") }
 static func rejects(_ data: Data, _ name: String) {
  do { _ = try ChromiumSessionImport.parse(data, sourceID: "fixture-A"); preconditionFailure(name) }
  catch { print("PASS \(name)") }
 }
 static func main() throws {
  let keep = SessionImportFixture.closedTab(11, selected: 1)
   + SessionImportFixture.command(5, Data([1]))
   + SessionImportFixture.navigation(11, 5, "https://example.test/previous", commandID: 1)
   + SessionImportFixture.navigation(11, 9, "https://example.test/current", "Закрытая 🌲", commandID: 1)
   + SessionImportFixture.navigation(11, 17, "https://example.test/next", commandID: 1)
  let removedWindow = SessionImportFixture.closedWindow(30, count: 2)
   + SessionImportFixture.closedTab(31)
   + SessionImportFixture.navigation(31, 3, "https://example.test/restored", commandID: 1)
   + SessionImportFixture.closedTab(32)
   + SessionImportFixture.navigation(32, 9, "https://example.test/unrestored", commandID: 1)
   + SessionImportFixture.command(2, SessionImportFixture.int(30))
  let unsafeClosed = SessionImportFixture.closedTab(41)
   + SessionImportFixture.navigation(41, 8, "https://example.test/form", flags: 1, commandID: 1)
  let window = SessionImportFixture.closedWindow(50, count: 1)
   + SessionImportFixture.closedTab(51, timestamp: 0)
   + SessionImportFixture.navigation(51, 8, "https://example.test/window", commandID: 1)
  let closedFixture = SessionImportFixture.file(keep + removedWindow + unsafeClosed + window)
  let closedHistory = try ChromiumSessionImport.parseClosed(closedFixture, sourceID: "closed-test")
  check(closedHistory.tabs.map(\.url) == ["https://example.test/current", "https://example.test/window"] && closedHistory.skippedTabs == 1 && closedHistory.windowCount == 1,
        "closed import retains ordinary records and excludes restored windows and POST selections")
  let closedEntry = closedHistory.tabs[0]
  check(closedEntry.pinned && closedEntry.title == "Закрытая 🌲" && closedEntry.navigationTrail?.selected == 1 &&
        closedEntry.navigationTrail?.entries.map(\.url) == ["https://example.test/previous", "https://example.test/current", "https://example.test/next"],
        "closed navigation selection uses its index in the retained sequence and keeps both directions")
  let repeatedClosure = try ChromiumSessionImport.parseClosed(closedFixture, sourceID: "closed-test")
  check(repeatedClosure.tabs.map(\.id) == closedHistory.tabs.map(\.id), "closed history replay has stable identities")
  let renumbered = SessionImportFixture.closedTab(91, selected: 1)
   + SessionImportFixture.navigation(91, 5, "https://example.test/previous", commandID: 1)
   + SessionImportFixture.navigation(91, 9, "https://example.test/current", commandID: 1)
   + SessionImportFixture.navigation(91, 17, "https://example.test/next", commandID: 1)
  let duplicateClosure = try ChromiumSessionImport.parseClosed(SessionImportFixture.file(keep + renumbered), sourceID: "closed-test")
  check(duplicateClosure.tabs.count == 2 && Set(duplicateClosure.tabs.map(\.id)).count == 2,
        "identical records remain distinct by occurrence")
  let rewritten = try ChromiumSessionImport.parseClosed(SessionImportFixture.file(renumbered), sourceID: "closed-test")
  check(rewritten.tabs[0].id == closedEntry.id, "renumbering tab IDs does not change closed import identity")
  do {
   _ = try ChromiumSessionImport.parseClosed(SessionImportFixture.file(SessionImportFixture.closedWindow(50, count: 2)
    + SessionImportFixture.closedTab(51) + SessionImportFixture.navigation(51, 0, "https://example.test/", commandID: 1)), sourceID: "closed-test")
   preconditionFailure("partial closed window accepted")
  } catch { print("PASS incomplete closed windows reject the snapshot") }

  let first = SessionImportFixture.window(10) + SessionImportFixture.tab(11, index: 0, url: "https://example.test/older") + SessionImportFixture.tab(12, index: 1)
  let updates = SessionImportFixture.navigation(11, 1, "https://example.test/newer") + SessionImportFixture.command(7, SessionImportFixture.pair(11, 0)) + SessionImportFixture.command(12, SessionImportFixture.int(11) + Data([1, 0, 0, 0])) + SessionImportFixture.command(8, SessionImportFixture.pair(10, 0)) + SessionImportFixture.command(20, SessionImportFixture.int(10))
  let original = SessionImportFixture.file(first + updates)
  let session = try ChromiumSessionImport.parse(original, sourceID: "fixture-A")
  check(session.tabs.count == 2, "replay returns current tabs instead of every historical URL")
  check(session.tabs[0].url == "https://example.test/older", "the selected navigation wins even when a later entry was written")
  check(session.tabs[0].title == "Страница 🌲", "Pickle UTF-16 titles survive Cyrillic and surrogate pairs")
  check(session.tabs[0].pinned && !session.tabs[1].pinned, "replay preserves independent pinned state")
  check(session.selectedID == session.tabs[0].id, "selected tab and active window identify the original selection")
  check(session.windowCount == 1 && session.skippedTabs == 0, "preview counts only transferable windows and tabs")
  check(try ChromiumSessionImport.parse(original, sourceID: "fixture-A").tabs.map(\.id) == session.tabs.map(\.id), "the same snapshot produces stable import identities")
  check(try ChromiumSessionImport.parse(original, sourceID: "fixture-B").tabs.map(\.id) != session.tabs.map(\.id), "different source snapshots cannot collide by numeric tab ID")
  let duplicates = try ChromiumSessionImport.parse(SessionImportFixture.file(SessionImportFixture.window(10) + SessionImportFixture.tab(11) + SessionImportFixture.tab(12, index: 1)), sourceID: "fixture")
  check(duplicates.tabs.count == 2 && Set(duplicates.tabs.map(\.id)).count == 2, "duplicate URLs in different tabs remain distinct tabs")
  let closed = try ChromiumSessionImport.parse(SessionImportFixture.file(first + SessionImportFixture.command(16, SessionImportFixture.int(11) + Data(repeating: 0, count: 12))), sourceID: "fixture")
  check(closed.tabs.count == 1 && closed.tabs[0].sourceTabID == 12, "a closed tab is absent from migration")
  let windows = SessionImportFixture.window(10) + SessionImportFixture.tab(11) + SessionImportFixture.window(20) + SessionImportFixture.tab(21, window: 20) + SessionImportFixture.command(20, SessionImportFixture.int(20))
  let many = try ChromiumSessionImport.parse(SessionImportFixture.file(windows), sourceID: "fixture")
  check(many.windowCount == 2 && many.tabs[0].sourceWindowID == 20, "the active source window is ordered first")
  let closedWindow = try ChromiumSessionImport.parse(SessionImportFixture.file(windows + SessionImportFixture.command(17, SessionImportFixture.int(10) + Data(repeating: 0, count: 12))), sourceID: "fixture")
  check(closedWindow.tabs.count == 1 && closedWindow.tabs[0].sourceWindowID == 20, "closing a source window excludes all its tabs")
  let reordered = try ChromiumSessionImport.parse(SessionImportFixture.file(first + SessionImportFixture.command(2, SessionImportFixture.pair(11, 1)) + SessionImportFixture.command(2, SessionImportFixture.pair(12, 0))), sourceID: "fixture")
  check(reordered.tabs.map(\.sourceTabID) == [12, 11], "tab moves are replayed in their final source order")
  let entries = SessionImportFixture.window(10) + SessionImportFixture.tab(11, url: "https://example.test/a") + SessionImportFixture.navigation(11, 1, "https://example.test/b") + SessionImportFixture.navigation(11, 2, "https://example.test/c")
  let prunedBack = try ChromiumSessionImport.parse(SessionImportFixture.file(entries + SessionImportFixture.command(5, SessionImportFixture.pair(11, 1)) + SessionImportFixture.command(7, SessionImportFixture.pair(11, 0))), sourceID: "fixture")
  check(prunedBack.tabs[0].url == "https://example.test/a", "pruning navigation from the back removes superseded entries")
  let prunedFront = try ChromiumSessionImport.parse(SessionImportFixture.file(entries + SessionImportFixture.command(11, SessionImportFixture.pair(11, 1)) + SessionImportFixture.command(7, SessionImportFixture.pair(11, 0))), sourceID: "fixture")
  check(prunedFront.tabs[0].url == "https://example.test/b", "pruning from the front shifts remaining navigation indices")
  let prunedRange = try ChromiumSessionImport.parse(SessionImportFixture.file(entries + SessionImportFixture.command(24, SessionImportFixture.pair(11, 1) + SessionImportFixture.int(1)) + SessionImportFixture.command(7, SessionImportFixture.pair(11, 1))), sourceID: "fixture")
  check(prunedRange.tabs[0].url == "https://example.test/c", "range pruning shifts later navigation to the correct index")
  let sparse = SessionImportFixture.window(10) + SessionImportFixture.tab(11, url: "https://example.test/first") + SessionImportFixture.navigation(11, 5, "https://example.test/sparse")
  check(try ChromiumSessionImport.parse(SessionImportFixture.file(sparse + SessionImportFixture.command(7, SessionImportFixture.pair(11, 2))), sourceID: "fixture").tabs[0].url == "https://example.test/sparse", "a missing navigation index selects the next stored entry like Chromium")
  check(try ChromiumSessionImport.parse(SessionImportFixture.file(sparse + SessionImportFixture.command(7, SessionImportFixture.pair(11, 99))), sourceID: "fixture").tabs[0].url == "https://example.test/sparse", "a navigation index beyond stored history clamps to its last entry")
  let sourceTrail = SessionImportFixture.window(10) + SessionImportFixture.tab(11, url: "https://example.test/back")
    + SessionImportFixture.navigation(11, 1, "https://example.test/form", flags: 1)
    + SessionImportFixture.navigation(11, 2, "https://example.test/current", "Текущая")
    + SessionImportFixture.navigation(11, 3, "https://example.test/forward")
    + SessionImportFixture.navigation(11, 4, "https://user:secret@example.test/credentials")
    + SessionImportFixture.navigation(11, 5, "https://example.test/oauth?code=do-not-copy")
    + SessionImportFixture.navigation(11, 6, "https://example.test/old-format", flags: nil)
  let trailSession = try ChromiumSessionImport.parse(SessionImportFixture.file(sourceTrail + SessionImportFixture.command(7, SessionImportFixture.pair(11, 2))), sourceID: "fixture")
  let trail = trailSession.tabs[0].navigationTrail
  check(trail?.entries.map(\.url) == ["https://example.test/back", "https://example.test/current", "https://example.test/forward"]
        && trail?.selected == 1 && trail?.entries[1].title == "Текущая", "portable Back and Forward preserve order and skip POST, credentials, authorization and unknown methods")
  let postSelection = try ChromiumSessionImport.parse(SessionImportFixture.file(sourceTrail + SessionImportFixture.command(7, SessionImportFixture.pair(11, 1))), sourceID: "fixture")
  check(postSelection.tabs[0].url == "https://example.test/form" && postSelection.tabs[0].navigationTrail == nil,
        "POST-selected tab keeps legacy address import without pretending to restore the submission")
  let unsafe = try ChromiumSessionImport.parse(SessionImportFixture.file(SessionImportFixture.window(10) + SessionImportFixture.tab(11, url: "javascript:alert(1)") + SessionImportFixture.tab(12, index: 1) + SessionImportFixture.tab(13, index: 2, url: "data:text/html,unsafe")), sourceID: "fixture")
  check(unsafe.tabs.count == 1 && unsafe.skippedTabs == 2, "executable and unsupported URL schemes are reported without being imported")
  let home = try ChromiumSessionImport.parse(SessionImportFixture.file(SessionImportFixture.window(10) + SessionImportFixture.tab(11, url: "chrome://newtab/") + SessionImportFixture.tab(12, index: 1, url: "chrome://ntp/") + SessionImportFixture.tab(13, index: 2, url: "about:blank")), sourceID: "fixture")
  check(home.tabs.map(\.url) == ["taiga://newtab", "taiga://newtab", "about:blank"], "Chrome and Yandex home pages become the native TAIGA home")
  let appWindow = try ChromiumSessionImport.parse(SessionImportFixture.file(first + SessionImportFixture.window(20, type: 2) + SessionImportFixture.tab(21, window: 20)), sourceID: "fixture")
  check(appWindow.tabs.count == 2 && appWindow.windowCount == 1, "nonordinary service windows do not masquerade as browser tabs")
  let metadata = try ChromiumSessionImport.parse(SessionImportFixture.file(first + SessionImportFixture.command(100, Data([1, 2, 3]))), sourceID: "fixture")
  check(metadata.ignoredCommands[100] == 1 && metadata.tabs.count == 2, "known Yandex-only metadata is explicitly counted")
  let incremental = SessionImportFixture.file(first) + SessionImportFixture.navigation(11, 1, "https://example.test/after-marker") + SessionImportFixture.command(7, SessionImportFixture.pair(11, 1))
  check(try ChromiumSessionImport.parse(incremental, sourceID: "fixture").tabs[0].url == "https://example.test/after-marker", "incremental records after the initial-state marker are replayed")
  check(try ChromiumSessionImport.parse(SessionImportFixture.file(first, version: 3), sourceID: "fixture").tabs.count == 2, "ordinary unencrypted Chromium version 3 is supported")
  rejects(SessionImportFixture.file(first, version: 5), "encrypted session versions are rejected without attempting key access")
  rejects(SessionImportFixture.file(first, version: 999), "unknown session versions are rejected")
  rejects(SessionImportFixture.file(first, marker: false), "an incomplete initial state without its marker is rejected")
  rejects(Data(original.dropLast()), "a truncated final record cannot produce partial migration")
  rejects(original + Data([1]), "a trailing partial size is rejected")
  rejects(SessionImportFixture.file(first + SessionImportFixture.command(7, SessionImportFixture.int(11))), "a malformed command payload is rejected")
  rejects(SessionImportFixture.file(first + SessionImportFixture.command(117)), "unknown Yandex commands cannot silently lose source state")
  rejects(SessionImportFixture.file(first + SessionImportFixture.command(100), version: 3), "Yandex-only commands are not accepted in an ordinary Chromium file")
  rejects(SessionImportFixture.file(first + SessionImportFixture.command(255, Data([1]))), "a malformed initial-state marker is rejected")
  rejects(SessionImportFixture.file(first + SessionImportFixture.navigation(11, -1, "https://example.test/invalid")), "a negative stored navigation index is rejected")
  rejects(SessionImportFixture.file(first + SessionImportFixture.command(12, SessionImportFixture.int(11) + Data([2, 0, 0, 0]))), "an invalid pinned-state boolean is rejected")
  rejects(SessionImportFixture.file(first + SessionImportFixture.command(24, SessionImportFixture.pair(11, Int32.max) + SessionImportFixture.int(1))), "a navigation prune cannot overflow the persisted index range")
  rejects(SessionImportFixture.file(SessionImportFixture.window(10) + SessionImportFixture.tab(11, url: "https://")), "a malformed web URL cannot become a successful empty migration")
  rejects(Data("not an SNSS file".utf8), "non-session input is rejected")
  do { _ = try ChromiumSessionImport.parse(original, sourceID: ""); preconditionFailure("empty identity") } catch { print("PASS a missing source identity is rejected") }
  do {
   _ = try ChromiumSessionImport.parse(Data(repeating: 0, count: 64 * 1024 * 1024 + 1), sourceID: "fixture")
   preconditionFailure("oversized input accepted")
  } catch SessionImportFailure.tooLarge { print("PASS oversized input is rejected before replay") }
  var costly = SessionImportFixture.window(10) + SessionImportFixture.tab(11)
  for index in 1..<1000 { costly += SessionImportFixture.navigation(11, Int32(index), "https://example.test/item") }
  for _ in 0..<6000 { costly += SessionImportFixture.command(24, SessionImportFixture.pair(11, 10_000) + SessionImportFixture.int(1)) }
  do {
   _ = try ChromiumSessionImport.parse(SessionImportFixture.file(costly), sourceID: "fixture")
   preconditionFailure("quadratic replay accepted")
  } catch SessionImportFailure.tooLarge { print("PASS repeated pruning has a bounded replay work budget") }
 }
}
