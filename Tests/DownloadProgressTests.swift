import Foundation

@main struct DownloadProgressTests {
 static func main() {
  typealias Transfer = DownloadProgressSummary.Transfer
  func check(_ value: @autoclosure () -> Bool, _ name: String) {
   precondition(value(), name); print("PASS \(name)")
  }
  let empty = DownloadProgressSummary([])
  check(empty.count == 0 && empty.percent == nil && empty.badge == nil, "idle clears the Dock badge")
  let single = DownloadProgressSummary([Transfer(percent: 37)])
  check(single.percent == 37 && single.badge == "37%", "a real percentage reaches the miniature badge")
  let weighted = DownloadProgressSummary([
   Transfer(percent: 50, received: 50, total: 100),
   Transfer(percent: 10, received: 90, total: 900),
  ])
  check(weighted.percent == 14 && weighted.count == 2, "concurrent files are weighted by bytes rather than averaged percentages")
  let legacy = DownloadProgressSummary([Transfer(percent: 20), Transfer(percent: 60)])
  check(legacy.percent == 40, "legacy events without byte counts retain a useful estimate")
  let unknown = DownloadProgressSummary([Transfer(percent: 40), Transfer(percent: -1)])
  check(unknown.percent == nil && unknown.badge == "↓2", "unknown length does not masquerade as a measured percentage")
  let paused = DownloadProgressSummary([Transfer(percent: 25, paused: true)])
  check(paused.isPaused && paused.percent == 25, "paused downloads keep their position")
  check(!DownloadProgressSummary([Transfer(percent: 10, paused: true), Transfer(percent: 20)]).isPaused,
        "one paused file does not mark other running downloads as paused")
  check(DownloadProgressSummary([Transfer(percent: 100)]).percent == 99,
        "an active transfer never announces completion before the engine finishes it")
  check(DownloadProgressSummary([Transfer(percent: 50, received: -5, total: 100)]).percent == 50,
        "invalid byte counters fall back to the actual engine percentage")
  check(DownloadProgressSummary([Transfer(percent: 2, received: .max, total: .max),
                                 Transfer(percent: 2, received: .max, total: .max)]).percent == 99,
        "large counters cannot overflow integer totals")
 }
}
