import CryptoKit
import Darwin
import Foundation

struct OfflineTranslationAsset: Codable, Sendable {
 let path: String
 let bytes: Int
 let sha256: String
 let decodedBytes: Int
 let decodedSHA256: String

 func matches(_ data: Data) -> Bool {
  data.count == bytes && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
 }
}

struct TranslationPackCache: Sendable {
 let directory: URL
 private let legacyDirectories: [URL]

 static func forProfile(_ profileDirectory: URL) -> Self {
  let local = profileDirectory.appending(path: "TranslationPacks", directoryHint: .isDirectory)
  let environment = ProcessInfo.processInfo.environment
  let bundle = Bundle.main.bundleIdentifier
  guard !AppConfiguration.isPrivate, environment["TAIGA_DATA_DIR"] == nil, environment["TAIGA_DEFAULTS_SUITE"] == nil,
        bundle == "app.taiga.browser" || bundle == "app.taiga.browser.agent",
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
   return .init(directory: local, legacyDirectories: [])
  }
  let legacy = ["TAIGA", "TAIGA Agent"].map {
   support.appending(path: $0, directoryHint: .isDirectory).appending(path: "TranslationPacks", directoryHint: .isDirectory)
  }
  guard legacy.contains(where: { $0.standardizedFileURL.path == local.standardizedFileURL.path }),
        let shared = shared(in: support, legacyDirectories: legacy) else {
   return .init(directory: local, legacyDirectories: [])
  }
  return shared
 }

 static func shared(in support: URL, legacyDirectories: [URL]) -> Self? {
  let root = support.appending(path: "TAIGA Shared", directoryHint: .isDirectory)
  let packs = root.appending(path: "TranslationPacks", directoryHint: .isDirectory)
  let locks = packs.appending(path: ".locks", directoryHint: .isDirectory)
  do {
   for folder in [root, packs, locks] {
    guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path else { return nil }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    guard privateDirectory(folder) else { return nil }
   }
   return .init(directory: packs, legacyDirectories: legacyDirectories)
  } catch { return nil }
 }

 private static func privateDirectory(_ url: URL) -> Bool {
  var info = stat()
  return url.resolvingSymlinksInPath().path == url.standardizedFileURL.path && lstat(url.path, &info) == 0 &&
   info.st_uid == getuid() && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) && info.st_mode & 0o077 == 0
 }

 func fileURL(_ asset: OfflineTranslationAsset) -> URL { directory.appending(path: asset.sha256 + ".zst") }

 func verifiedData(_ asset: OfflineTranslationAsset) -> Data? {
  Self.verifiedData(asset, at: fileURL(asset))
 }

 private static func verifiedData(_ asset: OfflineTranslationAsset, at url: URL) -> Data? {
  var info = stat()
  guard lstat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
        info.st_uid == getuid(), info.st_size == asset.bytes,
        let data = try? Data(contentsOf: url, options: .mappedIfSafe), asset.matches(data) else { return nil }
  return data
 }

 func adopt(_ asset: OfflineTranslationAsset) throws -> URL? {
  for folder in legacyDirectories where Self.privateDirectory(folder) {
   let source = folder.appending(path: asset.sha256 + ".zst")
   guard let data = Self.verifiedData(asset, at: source) else { continue }
   let target = fileURL(asset)
   if (try? FileManager.default.linkItem(at: source, to: target)) != nil, verifiedData(asset) != nil { return target }
   return try store(data, for: asset)
  }
  return nil
 }

 func store(_ data: Data, for asset: OfflineTranslationAsset) throws -> URL {
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let target = fileURL(asset)
  var info = stat()
  if lstat(target.path, &info) == 0,
     info.st_uid != getuid() || info.st_mode & mode_t(S_IFMT) != mode_t(S_IFREG) {
   throw CocoaError(.fileWriteNoPermission)
  }
  try data.write(to: target, options: .atomic)
  return target
 }

 func withAssetLock<Output: Sendable>(_ asset: OfflineTranslationAsset,
                                      _ operation: @Sendable () async throws -> Output) async throws -> Output {
  guard !legacyDirectories.isEmpty else { return try await operation() }
  let lock = directory.appending(path: ".locks/" + asset.sha256)
  let descriptor = Darwin.open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
  guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  defer { _ = Darwin.close(descriptor) }
  var info = stat()
  guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
        info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
   throw CocoaError(.fileWriteNoPermission)
  }
  while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
   let failure = errno
   guard failure == EWOULDBLOCK || failure == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
   try await Task.sleep(for: .milliseconds(125))
  }
  try Task.checkCancellation()
  return try await operation()
 }
}
