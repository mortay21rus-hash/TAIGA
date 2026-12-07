import Foundation

struct DownloadProgressSummary: Equatable, Sendable {
 struct Transfer: Sendable {
  let percent: Int
  var received: Int64? = nil
  var total: Int64? = nil
  var paused = false
 }
 let count: Int
 let percent: Int?
 let isPaused: Bool
 var badge: String? { count == 0 ? nil : percent.map { "\($0)%" } ?? "↓\(count)" }
 init(_ transfers: [Transfer]) {
  count = transfers.count
  isPaused = !transfers.isEmpty && transfers.allSatisfy(\.paused)
  guard !transfers.isEmpty else { percent = nil; return }
  let bytes = transfers.compactMap { row -> (received: Double, total: Double)? in
   guard let received = row.received, received >= 0, let total = row.total, total > 0 else { return nil }
   return (Double(min(received, total)), Double(total))
  }
  if bytes.count == transfers.count {
   let total = bytes.reduce(0.0) { $0 + $1.total }
   let received = bytes.reduce(0.0) { $0 + $1.received }
   percent = min(99, max(0, Int((100 * received / total).rounded(.down))))
  } else if transfers.allSatisfy({ $0.percent >= 0 }) {
   percent = min(99, Int((transfers.reduce(0.0) { $0 + Double(min(100, $1.percent)) } / Double(count)).rounded(.down)))
  } else { percent = nil }
 }
}
