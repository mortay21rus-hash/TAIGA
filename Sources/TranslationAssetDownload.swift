import Foundation
import os

struct TranslationAssetProgress: Comparable, Sendable {
 let attempt: Int
 let bytes: Int

 static func < (lhs: Self, rhs: Self) -> Bool { (lhs.attempt, lhs.bytes) < (rhs.attempt, rhs.bytes) }
}

typealias TranslationAssetProgressHandler = @Sendable (TranslationAssetProgress) -> Void

final class TranslationAssetDownload: NSObject, URLSessionDownloadDelegate, Sendable {
 private struct Request {
  let url: URL
  let bytes: Int64
  let attempt: Int
  let resumed: Bool
  let progress: TranslationAssetProgressHandler
  let complete: @Sendable (Result<URL, Error>) -> Void
  var lastReport: ContinuousClock.Instant?
  var reportedBytes: Int64 = 0
 }

 private let requests = OSAllocatedUnfairLock(initialState: [Int: Request]())
 private static let delegate = TranslationAssetDownload()
 private static let session: URLSession = {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.httpShouldSetCookies = false
  configuration.httpCookieStorage = nil
  configuration.urlCredentialStorage = nil
  configuration.urlCache = nil
  configuration.timeoutIntervalForRequest = 45
  configuration.timeoutIntervalForResource = 360
  return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
 }()

 static func download<Value: Sendable>(from url: URL, bytes: Int, progress: @escaping TranslationAssetProgressHandler,
                                       verify: @escaping @Sendable (URL) throws -> Value) async throws -> Value {
  progress(.init(attempt: 1, bytes: 0))
  do {
   return try await delegate.fetch(url, bytes: bytes, attempt: 1, resumeData: nil, progress: progress, verify: verify)
  } catch let error as URLError where [.networkConnectionLost, .timedOut, .notConnectedToInternet,
                                    .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
   // Foundation supplies resume data only when it can retain a partial file.
   let partial = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
   let resumeData = partial.flatMap { (1...2 * 1024 * 1024).contains($0.count) ? $0 : nil }
   progress(.init(attempt: 2, bytes: 0))
   try await Task.sleep(for: .milliseconds(350))
   return try await delegate.fetch(url, bytes: bytes, attempt: 2, resumeData: resumeData, progress: progress, verify: verify)
  }
 }

 private func fetch<Value: Sendable>(_ url: URL, bytes: Int, attempt: Int, resumeData: Data?,
                                     progress: @escaping TranslationAssetProgressHandler,
                                     verify: @escaping @Sendable (URL) throws -> Value) async throws -> Value {
  try await withCheckedThrowingContinuation { completion in
   let task = resumeData.map(Self.session.downloadTask(withResumeData:)) ?? Self.session.downloadTask(with: url)
   requests.withLock { requests in
    requests[task.taskIdentifier] = Request(url: url, bytes: Int64(bytes), attempt: attempt, resumed: resumeData != nil,
                                           progress: progress) { result in
     completion.resume(with: Result { try verify(result.get()) })
    }
   }
   task.resume()
  }
 }

 func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                 newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
  completionHandler(nil)
 }

 func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                 totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
  let now = ContinuousClock.now
  let update = requests.withLock { requests -> Request? in
   guard var request = requests[downloadTask.taskIdentifier] else { return nil }
   if totalBytesWritten > request.bytes { return requests.removeValue(forKey: downloadTask.taskIdentifier) }
   guard totalBytesWritten > request.reportedBytes,
         totalBytesWritten == request.bytes || (request.lastReport?.duration(to: now) ?? .seconds(1)) >= .milliseconds(150)
   else { return nil }
   request.lastReport = now
   request.reportedBytes = totalBytesWritten
   requests[downloadTask.taskIdentifier] = request
   return request
  }
  guard let update else { return }
  if totalBytesWritten > update.bytes {
   downloadTask.cancel()
   update.complete(.failure(URLError(.dataLengthExceedsMaximum)))
  } else {
   update.progress(.init(attempt: update.attempt, bytes: Int(totalBytesWritten)))
  }
 }

 func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
  guard let request = requests.withLock({ $0.removeValue(forKey: downloadTask.taskIdentifier) }) else { return }
  guard let response = downloadTask.response as? HTTPURLResponse, response.url == request.url,
        response.statusCode == 200 || (request.resumed && response.statusCode == 206) else {
   request.complete(.failure(URLError(.badServerResponse)))
   return
  }
  // The delegate's temporary file is available only until this callback returns.
  request.complete(.success(location))
 }

 func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
  requests.withLock { $0.removeValue(forKey: task.taskIdentifier) }?
   .complete(.failure(error ?? URLError(.badServerResponse)))
 }
}
