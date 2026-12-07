import Foundation

enum TranslationRequest: Codable, Sendable {
 struct Item: Codable, Sendable {
  let id: String
  let text: String
 }
 case availability([String])
 case translate(source: String, items: [Item])

 static let byteLimit = 1_048_576
}

enum TranslationReply: Codable, Sendable {
 enum Availability: String, Codable, Sendable {
  case installed, supported, unsupported
 }
 case availability([String: Availability])
 case translated([String: String])
 case missingModel
 case failed

 static let byteLimit = 4_194_304
}
