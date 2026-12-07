import Darwin
import Foundation
import os

enum TranslationWorkerError: LocalizedError {
 case unavailable, missingModel

 var errorDescription: String? {
  switch self {
  case .unavailable: "Служба перевода остановилась. Попробуй ещё раз."
  case .missingModel: "Для перевода этой страницы нужен языковой пакет."
  }
 }
}

struct TranslationWorker: Sendable {
 private static let queue = DispatchQueue(label: "app.taiga.translation", qos: .userInitiated)

 let executable: URL
 init(executable: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/TAIGA Translation")) {
  self.executable = executable
 }

 func run(_ request: TranslationRequest) async throws -> TranslationReply {
  let cancellation = OSAllocatedUnfairLock(initialState: false)
  let reply: TranslationReply = try await withTaskCancellationHandler {
   try await withCheckedThrowingContinuation { continuation in
    Self.queue.async {
     continuation.resume(with: Result {
      try exchange(request, cancelled: cancellation)
     })
    }
   }
  } onCancel: {
   cancellation.withLock { $0 = true }
  }
  try Task.checkCancellation()
  return reply
 }

 private func exchange(_ request: TranslationRequest, cancelled: OSAllocatedUnfairLock<Bool>) throws -> TranslationReply {
  let clock = ContinuousClock()
  let timeout: Duration
  switch request {
  case .availability: timeout = .seconds(8)
  case .translate: timeout = .seconds(45)
  }
  let deadline = clock.now.advanced(by: timeout)
  func check() throws {
   if cancelled.withLock({ $0 }) { throw CancellationError() }
   guard clock.now < deadline else { throw TranslationWorkerError.unavailable }
  }
  try check()
  let payload = try JSONEncoder().encode(request)
  guard payload.count <= TranslationRequest.byteLimit else { throw TranslationWorkerError.unavailable }
  var descriptors = [Int32](repeating: -1, count: 2)
  guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { throw TranslationWorkerError.unavailable }
  let socket = descriptors[0]
  defer { close(socket) }
  let channel = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
  var enabled: Int32 = 1
  // The browser must survive a helper that dies before reading its request.
  guard fcntl(socket, F_SETFD, FD_CLOEXEC) == 0,
        fcntl(channel.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0,
        fcntl(socket, F_SETFL, O_NONBLOCK) == 0,
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
   throw TranslationWorkerError.unavailable
  }

  let process = Process(), exited = DispatchSemaphore(value: 0)
  process.executableURL = executable
  process.standardInput = channel
  process.standardOutput = channel
  process.standardError = FileHandle.nullDevice
  process.terminationHandler = { _ in exited.signal() }
  do { try process.run() } catch { throw TranslationWorkerError.unavailable }
  defer {
   if process.isRunning { kill(process.processIdentifier, SIGKILL) }
   process.waitUntilExit()
  }
  // Only the helper owns the peer after launch, so its exit closes the socket.
  try channel.close()

  func waitFor(_ events: Int16) throws {
   var descriptor = pollfd(fd: socket, events: events, revents: 0)
   while true {
    try check()
    let result = poll(&descriptor, 1, 100)
    if result > 0 { return }
    if result < 0 && errno != EINTR { throw TranslationWorkerError.unavailable }
   }
  }

  try payload.withUnsafeBytes { buffer in
   guard let bytes = buffer.baseAddress else { throw TranslationWorkerError.unavailable }
   var sent = 0
   while sent < buffer.count {
    try waitFor(Int16(POLLOUT))
    let count = send(socket, bytes.advanced(by: sent), buffer.count - sent, 0)
    if count > 0 { sent += count }
    else if count == 0 || (errno != EINTR && errno != EAGAIN) { throw TranslationWorkerError.unavailable }
   }
  }
  guard shutdown(socket, SHUT_WR) == 0 else { throw TranslationWorkerError.unavailable }

  var response = Data()
  var bytes = [UInt8](repeating: 0, count: 16_384)
  while true {
   try waitFor(Int16(POLLIN))
   let count = bytes.withUnsafeMutableBytes { recv(socket, $0.baseAddress, $0.count, 0) }
   if count == 0 { break }
   if count < 0 {
    guard errno == EINTR || errno == EAGAIN else { throw TranslationWorkerError.unavailable }
    continue
   }
   guard response.count + count <= TranslationReply.byteLimit else { throw TranslationWorkerError.unavailable }
   response.append(contentsOf: bytes.prefix(count))
  }
  while exited.wait(timeout: .now() + .milliseconds(100)) == .timedOut { try check() }
  try check()
  guard process.terminationReason == .exit, process.terminationStatus == 0,
        let reply = try? JSONDecoder().decode(TranslationReply.self, from: response) else {
   throw TranslationWorkerError.unavailable
  }
  // A valid provider refusal is different from a dead or invalid helper. The
  // caller can recover with another on-device engine without retrying a crash.
  return reply
 }
}
