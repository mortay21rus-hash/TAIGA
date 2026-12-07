import Foundation

struct ExtensionActionTarget: Equatable, Sendable {
 var id: String; var url: String; var context: String?; var active: Bool; var window: Int
}
enum ExtensionTargetSelection {
 static func choose(pageURL: String, context: String?, window: Int, candidates: [ExtensionActionTarget]) -> String? {
  let matches = candidates.filter { $0.url == pageURL && $0.context == context && $0.window == window && $0.active }
  return matches.count == 1 ? matches[0].id : nil
 }
}
