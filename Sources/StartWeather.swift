import Foundation

struct StartWeatherSnapshot: Sendable {
 static let maximumResponseBytes = 3 * 1024 * 1024
 static let sourceURL = URL(string: "https://yandex.ru/pogoda/ru")!
 let temperature: Int
 let region: String
 let condition: String
 let symbol: String
 let fetchedAt: Date
 var temperatureText: String { temperature > 0 ? "+\(temperature)°" : temperature < 0 ? "−\(-temperature)°" : "0°" }
 func isFresh(at date: Date) -> Bool { (0..<1800).contains(date.timeIntervalSince(fetchedAt)) }

 static func parse(_ data: Data, fetchedAt: Date = .now) throws -> Self {
  guard data.count <= maximumResponseBytes, let html = String(data: data, encoding: .utf8) else { throw StartWeatherError.unavailable }
  func capture(_ pattern: String, in text: String) -> String? {
   guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
    let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
    let range = Range(match.range(at: 1), in: text) else { return nil }
   return String(text[range])
  }
  guard var paragraph = capture(#"<p\b[^>]*>\s*([^<]{1,2048},\s*погода\s+сейчас:[^<]{1,4096})</p>"#, in: html) else { throw StartWeatherError.unavailable }
  for (entity, value) in [("&nbsp;", " "), ("&#160;", " "), ("&minus;", "−"), ("&#8722;", "−"), ("&#x2212;", "−"), ("&deg;", "°"), ("&amp;", "&")] { paragraph = paragraph.replacingOccurrences(of: entity, with: value) }
  guard let region = capture(#"^(.{1,120}?),\s*погода\s+сейчас:"#, in: paragraph),
   let condition = capture(#"погода\s+сейчас:\s*([^.!]{1,120})[.!]"#, in: paragraph),
   let text = capture(#"Температура\s+воздуха\s*([+−–-]?\d{1,3})\s*°"#, in: paragraph),
   let temperature = Int(text.replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "–", with: "-")),
   (-90...60).contains(temperature) else { throw StartWeatherError.unavailable }
  // Read a bounded current-icon value from public serialized data, never execute it.
  let publicData = html.replacingOccurrences(of: "\\\"", with: "\"")
  let icon = capture(#""fact"\s*:\s*\{[^{}]{0,4096}"icon"\s*:\s*"([a-z_]{1,24})""#, in: publicData) ?? ""
  return .init(temperature: temperature, region: region.trimmingCharacters(in: .whitespacesAndNewlines), condition: condition.trimmingCharacters(in: .whitespacesAndNewlines), symbol: weatherSymbol(icon: icon, condition: condition), fetchedAt: fetchedAt)
 }
 private static func weatherSymbol(icon: String, condition: String) -> String {
  let text = condition.lowercased(), night = icon.hasSuffix("_n")
  if icon.contains("ts") || text.contains("гроз") { return "cloud.bolt.rain" }
  if (icon.contains("sn") && icon.contains("ra")) || (text.contains("снег") && text.contains("дожд")) { return "cloud.sleet" }
  if icon.contains("sn") || text.contains("снег") || text.contains("снеж") { return "cloud.snow" }
  if icon.contains("ra") || text.contains("дожд") || text.contains("морос") { return "cloud.rain" }
  if icon.contains("fg") || text.contains("туман") { return "cloud.fog" }
  if icon.contains("skc") || text.contains("ясно") { return night ? "moon.stars" : "sun.max" }
  if icon.contains("bkn") || icon.contains("few") || text.contains("малооблачно") || text.contains("прояснен") { return night ? "cloud.moon" : "cloud.sun" }
  return "cloud"
 }
}

enum StartWeatherError: Error { case unavailable }

private final class WeatherRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
 func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
  let url = request.url
  completionHandler(url?.scheme == "https" && url?.host == "yandex.ru" && url?.path.hasPrefix("/pogoda") == true ? request : nil)
 }
}

actor StartWeatherClient {
 static let shared = StartWeatherClient()
 private var cached: StartWeatherSnapshot?
 func current() async throws -> StartWeatherSnapshot {
  try Task.checkCancellation()
  if let cached, cached.isFresh(at: .now) { return cached }
  let configuration = URLSessionConfiguration.ephemeral
  configuration.httpShouldSetCookies = false
  configuration.httpCookieStorage = nil
  configuration.urlCache = nil
  configuration.timeoutIntervalForRequest = 15
  configuration.timeoutIntervalForResource = 20
  let session = URLSession(configuration: configuration)
  defer { session.invalidateAndCancel() }
  var request = URLRequest(url: StartWeatherSnapshot.sourceURL)
  request.setValue("ru-RU,ru;q=0.9", forHTTPHeaderField: "Accept-Language")
  request.setValue("text/html", forHTTPHeaderField: "Accept")
  let (bytes, response) = try await session.bytes(for: request, delegate: WeatherRedirectPolicy())
  guard let response = response as? HTTPURLResponse, response.statusCode == 200,
   response.url?.host == "yandex.ru", response.url?.path.hasPrefix("/pogoda") == true,
   response.mimeType == "text/html", response.expectedContentLength <= StartWeatherSnapshot.maximumResponseBytes else { throw StartWeatherError.unavailable }
  var data = Data()
  for try await byte in bytes {
   if data.count >= StartWeatherSnapshot.maximumResponseBytes { throw StartWeatherError.unavailable }
   data.append(byte)
  }
  try Task.checkCancellation()
  let result = try StartWeatherSnapshot.parse(data)
  cached = result
  return result
 }
}
