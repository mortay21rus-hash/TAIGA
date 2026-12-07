import Darwin
import Foundation
import Translation

@main struct PageTranslationHelper {
 static func main() async {
  // The browser has a shorter deadline. This also bounds a stranded helper.
  DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(EXIT_FAILURE) }
  do {
   var data = Data()
   while let next = try FileHandle.standardInput.read(upToCount: 16_384), !next.isEmpty {
    guard data.count + next.count <= TranslationRequest.byteLimit else { exit(EXIT_FAILURE) }
    data.append(next)
   }
   let request = try JSONDecoder().decode(TranslationRequest.self, from: data)
   let response = try JSONEncoder().encode(await perform(request))
   guard response.count <= TranslationReply.byteLimit else { exit(EXIT_FAILURE) }
   try FileHandle.standardOutput.write(contentsOf: response)
  } catch { exit(EXIT_FAILURE) }
 }

 private static func perform(_ request: TranslationRequest) async -> TranslationReply {
  let target = Locale.Language(identifier: "ru")
  switch request {
  case .availability(let languages):
   let availability = LanguageAvailability()
   var result: [String: TranslationReply.Availability] = [:]
   for language in languages {
    switch await availability.status(from: .init(identifier: language), to: target) {
    case .installed: result[language] = .installed
    case .supported: result[language] = .supported
    default: result[language] = .unsupported
    }
   }
   return .availability(result)
  case .translate(let source, let items):
   let session = TranslationSession(installedSource: .init(identifier: source), target: target)
   do {
    var result: [String: String] = [:]
    for start in stride(from: 0, to: items.count, by: 30) {
     let batch = items[start..<min(start + 30, items.count)].map {
      TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id)
     }
     for response in try await session.translations(from: batch) {
      if let id = response.clientIdentifier { result[id] = response.targetText }
     }
    }
    return .translated(result)
   } catch TranslationError.notInstalled {
    return .missingModel
   } catch {
    return .failed
   }
  }
 }
}
