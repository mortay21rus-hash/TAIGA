import AppKit
import Foundation
import ImageIO
import Vision

struct RecognizedPageText: Encodable, Sendable {
 struct Line: Codable, Sendable {
  struct Bounds: Codable, Sendable { let x: Double; let y: Double; let width: Double; let height: Double }
  let text: String
  let confidence: Double
  let bounds: Bounds
 }
 let text: String
 let lines: [Line]
 let imageWidth: Int
 let imageHeight: Int
 let coordinates = "normalized; origin at the top-left of the captured visible page"
}

enum PageTextRecognition {
 static func recognize(_ data: Data) async throws -> RecognizedPageText {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
        let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
        let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
        width > 0, height > 0, width <= 16384, height <= 16384, Double(width) * Double(height) <= 40_000_000,
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw BrowserFailure(message: "Снимок слишком большой для распознавания текста") }
  var request = RecognizeTextRequest()
  request.recognitionLevel = .accurate; request.usesLanguageCorrection = true; request.automaticallyDetectsLanguage = true
  request.minimumTextHeightFraction = 0.005
  let supported = Set(request.supportedRecognitionLanguages.map(\.maximalIdentifier))
  let preferred = [Locale.Language(identifier: "ru-RU"), Locale.Language(identifier: "en-US")].filter { supported.contains($0.maximalIdentifier) }
  if !preferred.isEmpty { request.recognitionLanguages = preferred }
  let observations = try await request.perform(on: image)
  try Task.checkCancellation()
  let lines: [RecognizedPageText.Line] = observations.compactMap { observation in
   guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return nil }
   let rect = observation.boundingBox.cgRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
   guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
   return .init(text: candidate.string, confidence: Double(candidate.confidence),
                bounds: .init(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height))
  }
  guard !lines.isEmpty else { throw BrowserFailure(message: "На видимой части страницы не удалось распознать текст") }
  return .init(text: lines.map(\.text).joined(separator: "\n"), lines: lines, imageWidth: width, imageHeight: height)
 }
}

extension BrowserModel {
 func recognizeVisiblePage(_ instance: BrowserInstance) async throws -> RecognizedPageText {
  guard !recognizingPageText, let tab = tabs.first(where: { $0.instance == instance && $0.live }) else { throw BrowserFailure(message: "Распознавание уже выполняется или страница закрыта") }
  let owner = profile, address = tab.url
  recognizingPageText = true; defer { recognizingPageText = false }
  let data = try await pageCaptureData(instance, kind: .visible)
  let result = try await PageTextRecognition.recognize(data)
  guard profile == owner, !isTransitioning, !closing, tabs.contains(where: { $0.instance == instance && $0.url == address }) else { throw CancellationError() }
  return result
 }
 func copyVisiblePageText() {
  guard canUsePageTools, !recognizingPageText, let tab = current else { return }
  let instance = tab.instance
  Task {
   do {
    let result = try await recognizeVisiblePage(instance)
    guard current?.instance == instance else { return }
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(result.text, forType: .string)
    status = "Распознано и скопировано: \(result.text.count) знаков"
   } catch is CancellationError { }
   catch { status = error.localizedDescription }
  }
 }
}
