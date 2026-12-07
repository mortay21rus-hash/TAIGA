import Foundation

@main struct UpdateAuthorizationTests {
 @MainActor static func main() async throws {
  let gate = DispatchSemaphore(value: 0)
  let authorizer = UpdateAuthorizer { _ in
   guard !Thread.isMainThread else { return -1 }
   guard gate.wait(timeout: .now() + 5) == .success else { return -2 }
   return 0
  }
  let job = try authorizer.start(path: "/synthetic/candidate.app")
  precondition(job.status == .pending)
  await Task.yield()
  precondition(authorizer.current?.status == .pending)
  do { _ = try authorizer.start(path: "/synthetic/other.app"); fatalError("concurrent authorization accepted") } catch {}
  gate.signal()
  for _ in 0..<100 where authorizer.current?.status == .pending { try await Task.sleep(for: .milliseconds(10)) }
  precondition(authorizer.current?.status == .authorized && authorizer.current?.code == 0)
  print("PASS update authorization runs off main thread and returns a pending job immediately")
  print("PASS concurrent update authorizations are rejected")
  let rejected = UpdateAuthorizer { _ in -67050 }
  _ = try rejected.start(path: "/synthetic/unsigned.app")
  for _ in 0..<100 where rejected.current?.status == .pending { try await Task.sleep(for: .milliseconds(10)) }
  precondition(rejected.current?.status == .failed && rejected.current?.code == -67050)
  let retry = try rejected.start(path: "/synthetic/retry.app")
  precondition(retry.status == .pending)
  print("PASS failed signature authorization reports its code and allows retry")
  do { _ = try authorizer.start(path: ""); fatalError("empty path accepted") } catch {}
  print("PASS empty update candidate is rejected")
 }
}
