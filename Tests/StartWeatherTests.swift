import Foundation

@main struct StartWeatherTests {
 static func main() throws {
  func check(_ value: @autoclosure () -> Bool, _ label: String) { guard value() else { fatalError("FAIL \(label)") }; print("PASS \(label)") }
  func html(_ current: String, extra: String = "") -> Data { Data("<html lang=\"ru\"><p>Почасовой прогноз: +18°</p><article><p class=\"A11Y_visuallyHidden__hash\">\(current)</p></article>\(extra)</html>".utf8) }
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let sample = try StartWeatherSnapshot.parse(html("Тестовый город, погода сейчас: Пасмурно. Температура воздуха +1°, ощущается как −3°. Влажность 90%."), fetchedAt: now)
  check(sample.temperature == 1 && sample.region == "Тестовый город" && sample.condition == "Пасмурно", "current temperature is distinct from hourly and feels-like values")
  check(sample.symbol == "cloud" && sample.temperatureText == "+1°", "current condition and positive temperature have native presentation")
  let negative = try StartWeatherSnapshot.parse(html("Северный город, погода сейчас: Снег. Температура воздуха &minus;11&deg;, ощущается как −20°."), fetchedAt: now)
  check(negative.temperature == -11 && negative.temperatureText == "−11°" && negative.symbol == "cloud.snow", "Unicode and encoded minus signs preserve negative temperatures")
  let clear = try StartWeatherSnapshot.parse(html("Город, погода сейчас: Ясно. Температура воздуха 0°, ощущается как −2°.", extra: #"<script>self.__next_f.push([1,"{\"fact\":{\"temperature\":0,\"icon\":\"skc_n\"}}"])</script>"#), fetchedAt: now)
  check(clear.symbol == "moon.stars" && clear.temperatureText == "0°", "public current icon distinguishes clear night without executing scripts")
  check(sample.isFresh(at: now.addingTimeInterval(1799)) && !sample.isFresh(at: now.addingTimeInterval(1800)), "in-memory weather expires after thirty minutes")
  for invalid in [
   Data("<html>SmartCaptcha</html>".utf8),
   html("Город, погода сейчас: Облачно. Ощущается как −3°."),
   html("Город, погода сейчас: Облачно. Температура воздуха +140°."),
   Data("<p>Завтра: Температура воздуха +20°</p>".utf8),
   Data(repeating: 65, count: StartWeatherSnapshot.maximumResponseBytes + 1),
   Data([0xff, 0xfe, 0xff])
  ] {
   var rejected = false
   do { _ = try StartWeatherSnapshot.parse(invalid, fetchedAt: now) } catch { rejected = true }
   check(rejected, "invalid or oversized weather never becomes a fabricated observation")
  }
 }
}
