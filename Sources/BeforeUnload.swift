import CoreFoundation
import Foundation

private struct BeforeUnloadState: Decodable {
 let dialogID: String
 let reload: Bool
 let ready: Bool

 init?(instance: BrowserInstance) {
  guard let buffer = TAEngineCopyBeforeUnload(instance.id, instance.generation) else { return nil }
  defer { free(buffer) }
  guard let state = try? JSONDecoder().decode(Self.self, from: Data(String(cString: buffer).utf8)) else { return nil }
  self = state
 }

 func status(for instance: BrowserInstance) -> [String: Any] {
  ["open": true, "tab": instance.id, "dialogID": dialogID, "reload": reload, "ready": ready]
 }

 func respond(to instance: BrowserInstance, accept: Any?) throws {
  guard let flag = accept as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
   throw BrowserFailure(message: "Укажи accept: true или false.")
  }
  guard ready, TAEngineRespondBeforeUnload(instance.id, instance.generation, dialogID, flag.boolValue) else {
   throw BrowserFailure(message: "Предупреждение ещё в очереди или уже закрыто.")
  }
 }
}

extension BrowserModel {
 func beforeUnloadCommand(tab: String?, _ arguments: [String: Any]) throws -> [String: Any] {
  let operation = arguments["operation"] as? String ?? "status"
  let keys = Set(arguments.keys)
  let instances = liveInstances
  switch operation {
  case "status":
   guard arguments["operation"] == nil || arguments["operation"] is String, keys.isSubset(of: ["operation"]) else {
    throw BrowserFailure(message: "Неверные параметры предупреждения о несохранённых данных.")
   }
   let candidates = tab.map { id in instances.filter { $0.id == id } } ?? instances
   var queued: [String: Any] = ["open": false]
   for instance in candidates {
    guard let state = BeforeUnloadState(instance: instance) else { continue }
    if state.ready { return state.status(for: instance) }
    queued = state.status(for: instance)
   }
   return queued
  case "respond":
   guard keys == ["operation", "dialogID", "accept"], let tab,
         let instance = instances.first(where: { $0.id == tab }),
         let dialogID = arguments["dialogID"] as? String,
         let state = BeforeUnloadState(instance: instance), state.dialogID == dialogID else {
    throw BrowserFailure(message: "Нужны вкладка и ID текущего предупреждения.")
   }
   try state.respond(to: instance, accept: arguments["accept"])
   return ["requested": true]
  default:
   throw BrowserFailure(message: "Неизвестное действие с предупреждением.")
  }
 }

 func handleNativeBeforeUnload(tab: String, _ arguments: [String: Any]) throws -> Bool {
  guard let instance = liveInstances.first(where: { $0.id == tab }),
        let state = BeforeUnloadState(instance: instance) else { return false }
  guard Set(arguments.keys).isSubset(of: ["accept", "promptText"]),
        arguments["promptText"] == nil || arguments["promptText"] is String else {
   throw BrowserFailure(message: "Неверные параметры ответа на предупреждение.")
  }
  try state.respond(to: instance, accept: arguments["accept"])
  return true
 }
}
