import Foundation

struct MemoryCandidate: Equatable, Sendable {
 var instance: BrowserInstance
 var url: String
 var lastUsed: Date
 var selected = false, hiddenSelection = false, pinned = false, loading = false, transient = false
 var standalone = false, capturing = false, downloading = false
 func stillMatches(_ current: MemoryCandidate) -> Bool { self == current }
}
struct PageActivity: Sendable {
 var media = false, forms = false, embedded = false, webAudio = false, beforeUnload = false
 var webRTC = false, historyState = false, dormantMedia = false
 var liveUpdates = false
 var retainDocument = false
 var frameProof: String? = nil
 var protected: Bool { media || forms || (embedded && frameProof == nil) || webAudio || beforeUnload || webRTC || liveUpdates }
}
struct ScrollPosition: Codable, Equatable, Sendable {
 var url: String
 var x: Double
 var y: Double
}

enum MemoryPressureLevel: Int, Sendable {
 case warning = 1, critical

 var minimumIdle: TimeInterval { self == .warning ? 120 : 30 }
 var inspectionLimit: Int { self == .warning ? 4 : 8 }
}

enum MemoryTrimTrigger: Equatable, Sendable {
 case idle, manual, pressure(MemoryPressureLevel)

 var pressureLevel: MemoryPressureLevel? {
  if case .pressure(let level) = self { return level }
  return nil
 }

 func minimumIdle(sleepMinutes: Int) -> TimeInterval? {
  if self == .manual { return 0 }
  guard sleepMinutes > 0 else { return nil }
  let requested = Double(sleepMinutes) * 60
  return min(requested, pressureLevel?.minimumIdle ?? requested)
 }
}

struct IdleMemoryRecheck {
 let candidate: MemoryCandidate
 let revision: UUID
 let checkedAt: ContinuousClock.Instant

 func delays(_ trigger: MemoryTrimTrigger, candidate: MemoryCandidate, revision: UUID,
             now: ContinuousClock.Instant = .now) -> Bool {
  trigger == .idle && self.revision == revision && self.candidate.stillMatches(candidate)
   && now < checkedAt + .seconds(180)
 }
}

struct MemoryPressureQueue {
 private(set) var pending: MemoryPressureLevel?
 private var lastRun: (level: MemoryPressureLevel, time: ContinuousClock.Instant)?

 mutating func enqueue(_ level: MemoryPressureLevel, at now: ContinuousClock.Instant = .now) {
  if let lastRun, level.rawValue <= lastRun.level.rawValue, lastRun.time.duration(to: now) < .seconds(60) { return }
  if let pending, pending.rawValue >= level.rawValue { return }
  pending = level
 }

 mutating func take(at now: ContinuousClock.Instant = .now) -> MemoryPressureLevel? {
  guard let pending else { return nil }
  self.pending = nil
  lastRun = (pending, now)
  return pending
 }

 mutating func reset() { pending = nil; lastRun = nil }
}

enum TabMemoryPolicy {
 enum Decision: String { case protect, freeze, unload }
 static func decision(_ page: MemoryCandidate, activity: PageActivity?, historyCount: Int) -> Decision {
  guard (!page.selected || page.hiddenSelection), !page.pinned, !page.loading, !page.transient, !page.standalone,
   !page.capturing, !page.downloading, let url = URL(string: page.url),
   ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let activity, !activity.protected else { return .protect }
  let host = url.host?.lowercased() ?? ""
  let callSites = ["telegram.org", "max.ru", "chatgpt.com", "meet.google.com", "zoom.us", "teams.microsoft.com", "discord.com", "web.whatsapp.com", "telemost.yandex.ru"]
  guard !callSites.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return .protect }
  guard historyCount > 0 else { return .protect }
  if page.selected { return .freeze }
  return historyCount == 1 && activity.frameProof == nil && !activity.historyState && !activity.dormantMedia && !activity.retainDocument ? .unload : .freeze
 }
}
