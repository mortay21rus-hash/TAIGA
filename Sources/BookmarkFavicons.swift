import AppKit
import Foundation

struct BookmarkFaviconStore: Sendable {
 let directory: URL
 private static let maximumBytes = 2 * 1024 * 1024
 private static let maximumDocumentBytes = 4 * 1024 * 1024

 private func document(_ profile: String) throws -> URL {
  guard ["personal", "work", "agent"].contains(profile) else {
   throw BookmarkLibraryFailure.invalid("неизвестный профиль")
  }
  return directory.appendingPathComponent("bookmark-favicons-\(profile).json")
 }

 func load(profile: String) throws -> [String: Data] {
  let file = try document(profile)
  guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
  let data = try SessionImportStore.readFile(file, limit: Self.maximumDocumentBytes, cancellable: false)
  let images = try JSONDecoder().decode([String: Data].self, from: data).filter { FaviconImage.isCachedPNG($0.value) }
  guard images.values.reduce(0, { $0 + $1.count }) <= Self.maximumBytes else {
   throw BookmarkLibraryFailure.invalid("файл значков слишком большой")
  }
  return images
 }

 func merge(_ incoming: [String: Data], addresses: [String], profile: String) throws -> (images: [String: Data], added: Int) {
  let previous = try load(profile: profile)
  let allowed = Set(addresses)
  var images = previous.filter { allowed.contains($0.key) }
  var remaining = Self.maximumBytes - images.values.reduce(0, { $0 + $1.count })
  var added = 0
  for address in addresses where images[address] == nil {
   guard let icon = incoming[address], icon.count <= remaining, FaviconImage.isCachedPNG(icon) else { continue }
   images[address] = icon; remaining -= icon.count; added += 1
  }
  if images != previous {
   let file = try document(profile)
   let data = try JSONEncoder().encode(images)
   guard data.count <= Self.maximumDocumentBytes else {
    throw BookmarkLibraryFailure.invalid("файл значков слишком большой")
   }
   try data.write(to: file, options: .atomic)
   try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }
  return (images, added)
 }

 static func readSource(_ cache: URL, addresses: [String]) throws -> [String: Data] {
  guard !addresses.isEmpty else { return [:] }
  return try HistoryImport.readFavicons(cache, addresses: addresses, addressLimit: 10_000) {
   FaviconImage.png($0, maximumSourceDimension: 256)
  }
 }
}

extension BrowserModel {
 func bookmarkFavicon(_ address: String) -> NSImage? {
  tabs.first(where: { $0.url == address && $0.favicon != nil })?.favicon ?? bookmarkFavicons[address]
 }

 func restoreBookmarkFavicons() {
  let allowed = Set(bookmarks.map(\.url))
  let cached = try? BookmarkFaviconStore(directory: directory).load(profile: profile)
  bookmarkFavicons = (cached ?? [:]).filter { allowed.contains($0.key) }.compactMapValues(NSImage.init(data:))
 }

 @discardableResult func applyBookmarkFavicons(_ incoming: [String: Data]) throws -> Int {
  let result = try BookmarkFaviconStore(directory: directory).merge(incoming, addresses: bookmarks.map(\.url), profile: profile)
  bookmarkFavicons = result.images.compactMapValues(NSImage.init(data:))
  return result.added
 }

 func importBookmarkFavicons(_ source: URL, into owner: String) async throws -> [String: Any] {
  try ensureBookmarkEditing()
  guard profile == owner, !closing else { throw BrowserFailure(message: "Профиль изменился") }
  let addresses = bookmarks.map(\.url)
  let missing = addresses.filter { bookmarkFavicons[$0] == nil }
  let worker = Task.detached(priority: .utility) { try BookmarkFaviconStore.readSource(source, addresses: missing) }
  let images = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  try Task.checkCancellation()
  try ensureBookmarkEditing()
  guard profile == owner, !closing, addresses == bookmarks.map(\.url) else {
   throw BrowserFailure(message: "Профиль или адреса закладок изменились. Повтори перенос значков.")
  }
  let added = try applyBookmarkFavicons(images)
  let available = addresses.filter { bookmarkFavicons[$0] != nil }.count
  return ["profile": owner, "added": added, "available": available]
 }
}
