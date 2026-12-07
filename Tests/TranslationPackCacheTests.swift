import CryptoKit
import Foundation

@main struct TranslationPackCacheTests {
 static func main() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath()
   .appending(path: "taiga-pack-cache-tests-" + UUID().uuidString, directoryHint: .isDirectory)
  try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? fm.removeItem(at: root) }

  let data = Data("Public translation pack fixture".utf8)
  let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  let asset = OfflineTranslationAsset(path: "fixture", bytes: data.count, sha256: digest,
                                      decodedBytes: data.count, decodedSHA256: digest)
  let main = root.appending(path: "TAIGA/TranslationPacks", directoryHint: .isDirectory)
  let agent = root.appending(path: "TAIGA Agent/TranslationPacks", directoryHint: .isDirectory)
  for folder in [main, agent] {
   try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }
  let old = main.appending(path: digest + ".zst")
  try data.write(to: old)
  let bad = agent.appending(path: digest + ".zst")
  try Data(repeating: 0, count: data.count).write(to: bad)
  guard let first = TranslationPackCache.shared(in: root, legacyDirectories: [main, agent]),
        let second = TranslationPackCache.shared(in: root, legacyDirectories: [agent, main]) else {
   preconditionFailure("Both app roles must be able to open the same verified cache directory")
  }
  precondition(first.directory == second.directory)
  let target = first.fileURL(asset)
  let adopted = try await second.withAssetLock(asset) { try second.adopt(asset) }
  precondition(adopted == target && first.verifiedData(asset) == data)
  let originalInode = try fm.attributesOfItem(atPath: old.path)[.systemFileNumber] as? NSNumber
  let sharedInode = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
  precondition(originalInode != nil && originalInode == sharedInode, "Adoption copied the public payload")

  try fm.removeItem(at: target)
  let (entered, signal) = AsyncStream<Void>.makeStream()
  async let producer: Void = first.withAssetLock(asset) {
   precondition(first.verifiedData(asset) == nil)
   signal.yield(())
   signal.finish()
   try await Task.sleep(for: .milliseconds(100))
   let published = try first.adopt(asset)
   precondition(published == target)
  }
  for await _ in entered { break }
  async let consumer: Void = second.withAssetLock(asset) {
   precondition(second.verifiedData(asset) == data, "Cache writer was entered concurrently")
  }
  _ = try await (producer, consumer)

  let privateProfile = root.appending(path: "isolated", directoryHint: .isDirectory)
  let local = TranslationPackCache.forProfile(privateProfile)
  precondition(local.directory != first.directory && local.verifiedData(asset) == nil)
  print("PASS shared translation cache adoption, coalesced writers and isolated profile")
 }
}
