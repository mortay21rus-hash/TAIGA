import Foundation
import Observation

struct UpdateAuthorization: Codable, Equatable {
 enum Status: String, Codable { case pending, authorized, failed }
 let id: String
 var status: Status
 var code: Int32?
}

@MainActor @Observable final class UpdateAuthorizer {
 private(set) var current: UpdateAuthorization?
 private let authorize: @Sendable (String) -> Int32
 init(authorize: @escaping @Sendable (String) -> Int32) { self.authorize = authorize }

 func start(path: String) throws -> UpdateAuthorization {
  guard !path.isEmpty else { throw Failure.emptyPath }
  guard current?.status != .pending else { throw Failure.busy }
  let job = UpdateAuthorization(id: UUID().uuidString, status: .pending)
  current = job
  let worker = authorize
  Task { [weak self] in
   let result = await Task.detached(priority: .utility) { worker(path) }.value
   guard let self, self.current?.id == job.id else { return }
   self.current = UpdateAuthorization(id: job.id, status: result == 0 ? .authorized : .failed, code: result)
  }
  return job
 }

 enum Failure: LocalizedError {
  case emptyPath, busy
  var errorDescription: String? {
   switch self {
   case .emptyPath: "Нужен путь к новой сборке"
   case .busy: "Проверка обновления уже идёт"
   }
  }
 }
}
