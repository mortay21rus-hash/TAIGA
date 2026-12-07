import Foundation

@main struct SiteZoomTests {
 static func main() throws {
  func check(_ value: @autoclosure () -> Bool, _ message: String) {
   precondition(value(), message); print("PASS \(message)")
  }
  let input = Data(#"""
  {"partition":{"default_zoom_level":{"x":0},"per_host_zoom_levels":{
    "x":{"large.test":{"last_modified":"ignored","zoom_level":2.223901085741545},
         "smaller.test":-1.2239010857415447,"local.test":{"zoom_level":1},
         "boolean.test":true,"https://invalid.test/":2,"too-big.test":90},
    "x0102":{"separate.test":{"zoom_level":1}}
  }}}
  """#.utf8)
  let parsed = try SiteZoomImport.parse(input)
  check(parsed.entries.map(\.host) == ["large.test", "local.test", "smaller.test"] && parsed.skipped == 3,
        "reads the default storage partition and skips invalid hosts and levels")
  check(parsed.entries.map(\.percent) == [150, 120, 80], "saved levels convert to desktop zoom percentages")
  let current = SiteZoomState(defaultLevel: 0, entries: [.init(host: "local.test", level: 3)])
  let plan = SiteZoomPlan(snapshot: parsed, current: current)
  check(plan.additions.map(\.host) == ["large.test", "smaller.test"] && plan.existingCount == 1,
        "existing TAIGA site zoom takes precedence")
  let differentDefault = SiteZoomPlan(snapshot: parsed, current: .init(defaultLevel: 1.00001, entries: []))
  check(differentDefault.defaultCount == 1 && !differentDefault.additions.contains(where: { $0.host == "local.test" }),
        "an entry equal to the destination default needs no persisted override")
  for text in ["{}", "[]", #"{"partition":{"per_host_zoom_levels":{"x":[]}}}"#] {
   do { _ = try SiteZoomImport.parse(Data(text.utf8)); fatalError("invalid or empty site zoom accepted") } catch {}
  }
  print("PASS empty or malformed source never replaces settings")
 }
}
