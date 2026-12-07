import Foundation

@main struct EngineCapabilitiesTests {
 static func main() throws {
  func check(_ value: @autoclosure () -> Bool, _ name: String) {
   precondition(value(), name); print("PASS \(name)")
  }
  let decoder = JSONDecoder()
  let older = try decoder.decode(EngineFeatures.self, from: Data("{}".utf8))
  check(!older.dynamicFrameFreeze && !older.lifecycleHandlerFreeze,
        "an older SDK cannot imply support for document-preserving frame freezing")
  let current = try decoder.decode(EngineFeatures.self, from: Data(#"{"dynamicFrameFreeze":true,"lifecycleHandlerFreeze":true}"#.utf8))
  check(current.dynamicFrameFreeze && current.lifecycleHandlerFreeze,
        "native capability flags survive Swift decoding")
  let restored = try decoder.decode(EngineFeatures.self, from: JSONEncoder().encode(current))
  check(restored == current, "frame-freeze capabilities survive a typed roundtrip")
  for malformed in [#"{"dynamicFrameFreeze":1}"#, #"{"dynamicFrameFreeze":"true"}"#,
                    #"{"lifecycleHandlerFreeze":1}"#] {
   do {
    _ = try decoder.decode(EngineFeatures.self, from: Data(malformed.utf8))
    preconditionFailure("invalid native capability type was accepted")
   } catch { print("PASS malformed native freezing capability is rejected") }
  }
 }
}
