import Foundation

struct OfflineTranslationCatalog: Decodable, Sendable {
 let engine: OfflineTranslationAsset
 let packs: [String: [String: OfflineTranslationAsset]]
 let englishToRussian: [String: OfflineTranslationAsset]

 static let bundled: Self? = {
  guard let file = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "OfflineTranslation"),
        let data = try? Data(contentsOf: file) else { return nil }
  return try? JSONDecoder().decode(Self.self, from: data)
 }()

 static func supports(_ language: String) -> Bool { assets(from: language, to: language == "en" ? "ru" : "en") != nil }
 static var sourceLanguageCodes: [String] { ["en"] + (bundled.map { Array($0.packs.keys) } ?? []) }

 static func assets(from source: String, to target: String) -> [String: OfflineTranslationAsset]? {
  if target == "en" { return bundled?.packs[source] }
  if source == "en", target == "ru" { return bundled?.englishToRussian }
  return nil
 }
}

enum OfflineTranslationFailure: LocalizedError {
 case unavailable, invalidPack

 var errorDescription: String? {
  switch self {
  case .unavailable: "Дополнительный переводчик остановился. Попробуй ещё раз."
  case .invalidPack: "Не удалось проверить языковой пакет. Попробуй скачать его ещё раз."
  }
 }
}

actor TranslationAssetTransfers {
 private struct Waiter {
  let completion: CheckedContinuation<URL, Error>
  let progress: TranslationAssetProgressHandler
 }

 private struct Transfer {
  let id = UUID()
  let download: @Sendable (@escaping TranslationAssetProgressHandler) async throws -> URL
  var waiters: [UUID: Waiter] = [:]
  var progress: TranslationAssetProgress?
  var started = false
 }

 private let limit: Int
 private var active = 0
 private var queue: [URL] = []
 private var transfers: [URL: Transfer] = [:]

 // A language can require four model files plus the shared runtime.
 init(limit: Int = 5) {
  precondition(limit > 0)
  self.limit = limit
 }

 func load(_ target: URL, progress: @escaping TranslationAssetProgressHandler,
           download: @escaping @Sendable (@escaping TranslationAssetProgressHandler) async throws -> URL) async throws -> URL {
  let id = UUID()
  let file: URL = try await withTaskCancellationHandler {
   try Task.checkCancellation()
   return try await withCheckedThrowingContinuation { completion in
    if transfers[target] == nil {
     transfers[target] = Transfer(download: download)
     queue.append(target)
    }
    transfers[target]?.waiters[id] = Waiter(completion: completion, progress: progress)
    if let latest = transfers[target]?.progress { progress(latest) }
    startQueued()
   }
  } onCancel: {
   Task { await self.cancelWaiter(id, target: target) }
  }
  try Task.checkCancellation()
  return file
 }

 private func cancelWaiter(_ id: UUID, target: URL) {
  guard let waiter = transfers[target]?.waiters.removeValue(forKey: id) else { return }
  // Started transfers can populate the cache after their last tab leaves.
  if let transfer = transfers[target], !transfer.started && transfer.waiters.isEmpty {
   transfers.removeValue(forKey: target)
   queue.removeAll { $0 == target }
  }
  waiter.completion.resume(throwing: CancellationError())
 }

 private func startQueued() {
  while active < limit, !queue.isEmpty {
   let target = queue.removeFirst()
   guard let id = transfers[target]?.id, let download = transfers[target]?.download else { continue }
   transfers[target]?.started = true
   active += 1
   Task(priority: .utility) {
    let result: Result<URL, Error>
    do {
     result = .success(try await download { progress in
      Task { await self.publish(progress, target: target, id: id) }
     })
    }
    catch { result = .failure(error) }
    finish(target, result: result)
   }
  }
 }

 private func publish(_ progress: TranslationAssetProgress, target: URL, id: UUID) {
  guard let transfer = transfers[target], transfer.id == id else { return }
  if let last = transfer.progress, last >= progress { return }
  transfers[target]?.progress = progress
  for waiter in transfer.waiters.values { waiter.progress(progress) }
 }

 private func finish(_ target: URL, result: Result<URL, Error>) {
  let transfer = transfers.removeValue(forKey: target)
  active -= 1
  if let transfer {
   for waiter in transfer.waiters.values { waiter.completion.resume(with: result) }
  }
  startQueued()
 }
}

private enum OfflineTranslationDownloads {
 private static let transfers = TranslationAssetTransfers()

 static func file(_ asset: OfflineTranslationAsset, in cache: TranslationPackCache,
                  progress: @escaping TranslationAssetProgressHandler) async throws -> URL {
  let format = #"^main-workspace/translations-(models|wasm)-v2/[0-9a-f-]+\.zst$"#
  guard asset.path.range(of: format, options: .regularExpression) != nil,
        asset.sha256.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
        (1...64 * 1024 * 1024).contains(asset.bytes), (1...64 * 1024 * 1024).contains(asset.decodedBytes),
        let url = URL(string: "https://firefox-settings-attachments.cdn.mozilla.net/" + asset.path) else {
   throw OfflineTranslationFailure.invalidPack
  }
  let target = cache.fileURL(asset)
  if cache.verifiedData(asset) != nil { return target }
  return try await transfers.load(target, progress: progress) { report in
   try await cache.withAssetLock(asset) {
    // The other process may have finished while this request waited.
    if cache.verifiedData(asset) != nil { return target }
    if let adopted = try cache.adopt(asset) { return adopted }
    return try await TranslationAssetDownload.download(from: url, bytes: asset.bytes, progress: report) { temporary in
     guard try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.bytes else {
      throw OfflineTranslationFailure.invalidPack
     }
     let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
     guard asset.matches(data) else { throw OfflineTranslationFailure.invalidPack }
     return try cache.store(data, for: asset)
    }
   }
  }
 }
}

struct TranslationPackProgress: Equatable, Sendable {
 let source: String
 let target: String
 let receivedBytes: Int
 let totalBytes: Int
 let retrying: Bool

 var fraction: Double { Double(receivedBytes) / Double(totalBytes) }
 var percent: Int { receivedBytes * 100 / totalBytes }
}

@MainActor private final class TranslationPackDownload {
 private let source: String
 private let target: String
 private let sizes: [String: Int]
 private let total: Int
 private let report: @MainActor (TranslationPackProgress?) -> Void
 private var received: [String: TranslationAssetProgress] = [:]
 private var verified: Set<String> = []
 private var finished = false

 init(source: String, target: String, assets: [String: OfflineTranslationAsset],
      report: @escaping @MainActor (TranslationPackProgress?) -> Void) {
  self.source = source
  self.target = target
  self.report = report
  sizes = assets.mapValues(\.bytes)
  total = sizes.values.reduce(0, +)
 }

 func receive(_ progress: TranslationAssetProgress, asset: String) {
  guard !finished, !verified.contains(asset) else { return }
  if let last = received[asset], last >= progress { return }
  received[asset] = progress
  publish()
 }

 func didVerify(_ asset: String) {
  verified.insert(asset)
  if !received.isEmpty { publish() }
 }

 func finish() {
  finished = true
  if !received.isEmpty { report(nil) }
 }

 private func publish() {
  let bytes = sizes.reduce(0) { sum, asset in
   sum + (verified.contains(asset.key) ? asset.value : received[asset.key]?.bytes ?? 0)
  }
  let retrying = received.contains { !verified.contains($0.key) && $0.value.attempt > 1 }
  report(.init(source: source, target: target, receivedBytes: bytes, totalBytes: total, retrying: retrying))
 }
}

@MainActor final class OfflineTranslation {
 static let shared = OfflineTranslation()
 private var pending: [String: CheckedContinuation<[String?], Error>] = [:]

 private struct Work: Encodable {
  let language: String
  let target: String
  let engine: OfflineTranslationAsset
  let assets: [String: OfflineTranslationAsset]
  let items: [String]
 }

 func translate(from language: String, to target: String, items: [TranslationRequest.Item],
                directory: URL, progress: @escaping @MainActor (TranslationPackProgress?) -> Void) async throws -> [TranslationRequest.Item] {
  guard let catalog = OfflineTranslationCatalog.bundled, let pack = OfflineTranslationCatalog.assets(from: language, to: target) else {
   throw OfflineTranslationFailure.unavailable
  }
  let request = Work(language: language, target: target, engine: catalog.engine, assets: pack,
                     items: items.map { OfflineTranslationText.modelInput($0.text, language: language) })
  let data = try JSONEncoder().encode(request)
  guard data.count <= TranslationRequest.byteLimit else { throw OfflineTranslationFailure.unavailable }
  var required = pack
  required["engine"] = catalog.engine
  let cache = TranslationPackCache.forProfile(directory)
  let download = TranslationPackDownload(source: language, target: target, assets: required, report: progress)
  let paths = try await withThrowingTaskGroup(of: (String, String).self) { group in
   defer { download.finish() }
   for (type, asset) in required {
    group.addTask {
     let file = try await OfflineTranslationDownloads.file(asset, in: cache) { [weak download] progress in
      Task { @MainActor in download?.receive(progress, asset: type) }
     }
     return (type, file.path)
    }
   }
   var paths: [String: String] = [:]
   for try await (type, path) in group {
    paths[type] = path
    download.didVerify(type)
   }
   return paths
  }
  let encodedPaths = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
  let result = try await evaluate(paths: encodedPaths, request: String(decoding: data, as: UTF8.self))
  guard result.count == items.count else { throw OfflineTranslationFailure.unavailable }
  return zip(items, result).compactMap { item, value in
   guard let value, OfflineTranslationText.preservesValues(item.text, value) else { return nil }
   return .init(id: item.id, text: value)
  }
 }

 private func evaluate(paths: String, request: String) async throws -> [String?] {
  let id = UUID().uuidString
  let deadline = Task {
   try? await Task.sleep(for: .seconds(40))
   if !Task.isCancelled { stop(id, error: OfflineTranslationFailure.unavailable) }
  }
  defer { deadline.cancel() }
  return try await withTaskCancellationHandler {
   try Task.checkCancellation()
   return try await withCheckedThrowingContinuation { continuation in
    pending[id] = continuation
    if !TAEngineStartOfflineTranslation(id, paths, request) {
     pending.removeValue(forKey: id)?.resume(throwing: OfflineTranslationFailure.unavailable)
    }
   }
  } onCancel: {
   Task { @MainActor in self.stop(id, error: CancellationError()) }
  }
 }

 private func stop(_ id: String, error: Error) {
  guard let continuation = pending.removeValue(forKey: id) else { return }
  TAEngineCancelOfflineTranslation(id)
  continuation.resume(throwing: error)
 }

 func receive(_ event: [String: Any]) {
  guard let id = event["job"] as? String, let continuation = pending.removeValue(forKey: id) else { return }
  guard let output = event["output"] as? String,
        let result = try? JSONDecoder().decode([String?].self, from: Data(output.utf8)) else {
   continuation.resume(throwing: OfflineTranslationFailure.unavailable)
   return
  }
  continuation.resume(returning: result)
 }
}
