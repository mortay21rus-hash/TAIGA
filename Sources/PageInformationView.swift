import SwiftUI

extension BrowserModel {
 var pageInformationIdentity: String {
  let tab = current
  return [profile, tab?.id ?? "", tab?.generation ?? "", tab?.url ?? ""].joined(separator: "|")
 }
}

private struct PageInformation: Decodable {
 let url: String
 let secure: Bool
 let certificateErrors: Int
 let mixedContent: Int
 let issuer: String?
 let subject: String?
 var title: String {
  switch URL(string: url)?.scheme {
  case "chrome", "taiga", "chrome-extension": "Страница TAIGA"
  case "file": "Локальный файл"
  case "https": certificateErrors != 0 || !secure ? "Не удалось подтвердить безопасность" : mixedContent != 0 ? "Есть незащищённое содержимое" : "Соединение защищено"
  case "http": "Соединение не зашифровано"
  default: "Информация о странице"
  }
 }
 var origin: URL? {
  guard var parts = URLComponents(string: url), ["http", "https"].contains(parts.scheme ?? ""), parts.host != nil else { return nil }
  parts.user = nil; parts.password = nil; parts.path = ""; parts.query = nil; parts.fragment = nil
  return parts.url
 }
}

struct PageInformationView: View {
 @Bindable var model: BrowserModel
 @State private var information: PageInformation?
 let dismiss: () -> Void
 var body: some View {
  ScrollView {
  VStack(alignment: .leading, spacing: 14) {
   PanelHeading(title: URL(string: model.current?.url ?? "")?.host ?? "Страница", symbol: "globe", color: .blue, compact: true).textSelection(.enabled)
   if let information {
    Label(information.title, systemImage: information.secure && information.mixedContent == 0 ? "lock.shield" : "info.circle").font(.callout)
    if let issuer = information.issuer { LabeledContent("Сертификат", value: issuer).font(.caption).textSelection(.enabled) }
    if let subject = information.subject { LabeledContent("Выдан для", value: subject).font(.caption).textSelection(.enabled) }
    if let origin = information.origin {
     Divider()
     SitePermissionsControls(model: model)
     Divider()
     SiteDataControls(model: model)
     Button("Все разрешения и данные сайта…") {
      var route = URLComponents(string: "taiga://settings/content/siteDetails")!
      route.queryItems = [.init(name: "site", value: origin.absoluteString)]
      dismiss(); model.newTab(route.url!.absoluteString)
     }
    }
   } else { ProgressView().controlSize(.small) }
   Button("Исходный код страницы") { dismiss(); model.showPageSource() }.disabled(!model.canUsePageTools)
   Button("Исследовать страницу") { dismiss(); model.action(4) }.disabled(!model.canUsePageTools)
  }.padding(20)
  }.scrollBounceBehavior(.basedOnSize).frame(width: 370, height: information?.origin == nil ? 240 : 550).panelBackground()
   .task(id: model.pageInformationIdentity) {
    information = nil
    guard let id = model.current?.id, let data = TAEngineCopyPageInformation(id) else { return }
    defer { free(data) }
    information = try? JSONDecoder().decode(PageInformation.self, from: Data(String(cString: data).utf8))
   }
 }
}
