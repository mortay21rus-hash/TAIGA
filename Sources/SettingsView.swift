import AppKit
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
 case general, appearance, tabs, search, sites, privacy, downloads, translation, extensions, data, developer, agent, about
 var id: Self { self }
 var title: String {
  switch self {
  case .general: "Основные"
  case .appearance: "Внешний вид"
  case .tabs: "Вкладки и память"
  case .search: "Поиск"
  case .sites: "Настройки сайтов"
  case .privacy: "Приватность и пароли"
  case .downloads: "Загрузки"
  case .translation: "Языки и перевод"
  case .extensions: "Расширения"
  case .data: "Перенос данных"
  case .developer: "Разработка"
  case .agent: "Нейросети"
  case .about: "О TAIGA"
  }
 }
 var symbol: String {
  switch self {
  case .general: "gearshape"
  case .appearance: "paintpalette"
  case .tabs: "square.on.square"
  case .search: "magnifyingglass"
  case .sites: "globe"
  case .privacy: "lock.shield"
  case .downloads: "arrow.down.circle"
  case .translation: "character.bubble"
  case .extensions: "puzzlepiece.extension"
  case .data: "tray.and.arrow.down"
  case .developer: "chevron.left.forwardslash.chevron.right"
  case .agent: "sparkles"
  case .about: "leaf"
  }
 }
 var keywords: String {
  switch self {
  case .general: "запуск домашняя восстановление браузер по умолчанию"
  case .appearance: "тема светлая тёмная фон обои шрифты масштаб боковая панель"
  case .tabs: "вкладки группы память экономия процессы cpu сон"
  case .search: "поисковик яндекс google duckduckgo адресная строка"
  case .sites: "камера микрофон геолокация местоположение уведомления звук javascript изображения pdf разрешения внешние приложения"
  case .privacy: "пароли icloud apple touch id autofill автозаполнение куки cookies очистка история данные инкогнито защита фишинг угрозы"
  case .downloads: "скачать сохранение папка файлы загрузки pdf"
  case .translation: "языки русский перевод озвучка видео орфография текст"
  case .extensions: "дополнения расширения магазин"
  case .data: "импорт экспорт закладки история данные яндекс"
  case .developer: "разработка html css console network отладка инструменты"
  case .agent: "chatgpt codex нейросеть чат алиса гигачат grok claude qwen kimi"
  case .about: "версия сборка лицензии"
  }
 }
}

struct SettingsView: View {
 @Bindable var model: BrowserModel
 @State private var page: SettingsPage? = .general
 @State private var query = ""
 @State private var connectingPasswords = false
 @State private var message = ""
 @State private var searchSelection = "yandex"
 private var shownPages: [SettingsPage] { SettingsPage.allCases.filter { query.isEmpty || ($0.title + " " + $0.keywords).localizedCaseInsensitiveContains(query) } }
 var body: some View {
  NavigationSplitView {
   List(selection: $page) {
    ForEach(shownPages) { item in Label(item.title, systemImage: item.symbol).tag(item).padding(.vertical, 3) }
   }
   .listStyle(.sidebar)
   .navigationTitle("TAIGA")
   .searchable(text: $query, prompt: "Найти раздел")
   .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 255)
  } detail: {
   if shownPages.isEmpty { ContentUnavailableView.search(text: query) }
   else { Form { content }.formStyle(.grouped).navigationTitle((page ?? .general).title) }
  }
  .frame(minWidth: 780, minHeight: 550)
  .onChange(of: model.preferences) { model.preferencesChanged(); model.coordinator?.refreshWallpaper() }
  .onChange(of: query) { if !shownPages.contains(where: { $0 == page }) { page = shownPages.first } }
  .onAppear { searchSelection = model.currentSearchEngine(); page = SettingsPage(rawValue: model.settingsSection) ?? .general }
  .onChange(of: page) { if let page { model.settingsSection = page.rawValue } }
  .onChange(of: model.settingsRoute) { query = ""; page = SettingsPage(rawValue: model.settingsSection) ?? .general }
  .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in searchSelection = model.currentSearchEngine() }
  .onReceive(NotificationCenter.default.publisher(for: .taigaSearchEnginesChanged)) { _ in searchSelection = model.currentSearchEngine() }
 }
 @ViewBuilder private var content: some View {
  switch page ?? .general {
  case .general:
   Section("Запуск") {
    Toggle("Восстанавливать вкладки последнего сеанса", isOn: $model.preferences.restoreSession)
    TextField("Домашняя страница", text: $model.preferences.homePage, prompt: Text("https://example.com"))
    Toggle("Показывать кнопку домашней страницы", isOn: $model.preferences.showHomeButton)
   }
   Section("Браузер по умолчанию") {
    Button("Сделать TAIGA браузером по умолчанию…") { setDefaultBrowser() }
    Text("Ссылки из других приложений будут открываться в TAIGA.").font(.caption).foregroundStyle(.secondary)
    if !message.isEmpty { Text(message).font(.callout) }
   }
  case .appearance:
   Section("Оформление") {
    Picker("Тема", selection: $model.preferences.theme) { Text("Как в системе").tag("system"); Text("Светлая").tag("light"); Text("Тёмная").tag("dark") }
    Toggle("Показывать панель закладок", isOn: $model.preferences.showBookmarks)
    Toggle("Вкладки слева", isOn: $model.preferences.sidebar)
    Toggle("Панель мини-приложений", isOn: Binding(get: { model.miniApps.showRail }, set: { value in
     var next = model.miniApps; next.showRail = value
     do { try model.saveMiniApps(next) } catch { model.status = error.localizedDescription }
    }))
   }
   Section("Новая вкладка") {
    HStack { Text("Фоновое изображение"); Spacer(); Button("Выбрать фото…") { model.chooseWallpaper() }; Button("Фон TAIGA") { model.preferences.wallpaper = "" } }
    Slider(value: $model.preferences.shade, in: 0...0.55) { Text("Затемнение фона") }
   }
   Section("Режим чтения") { ReaderPreferencesControls(model: model) }
   Section("Содержимое страниц") {
    PageFontSettingsView(model: model)
    coreLink("Гарнитуры шрифтов", "fonts", "textformat")
    coreLink("Специальные возможности", "accessibility", "accessibility")
   }
   Section("Масштаб страниц") {
    if model.engine.features.siteZoomImport && !AppConfiguration.isPrivate {
     PageZoomSettingsView(model: model).id(model.profile)
    } else {
     coreLink("Масштаб страниц", "appearance", "plus.magnifyingglass")
    }
   }
  case .tabs:
   Section("Вкладки") {
    Text("Вкладки занимают максимум два ряда. Остальные доступны прокруткой.")
    Toggle("Восстанавливать последнюю сессию при запуске", isOn: $model.preferences.restoreSession)
    Button("Открыть последнюю закрытую вкладку") { model.reopenClosedTab() }
   }
   Section("Экономия памяти") {
    Picker("Экономить память после бездействия", selection: $model.preferences.sleepMinutes) { Text("Никогда").tag(0); Text("Через 5 минут").tag(5); Text("Через 15 минут").tag(15); Text("Через 30 минут").tag(30) }
    Button("Освободить память сейчас") { Task { _ = await model.trimMemory(trigger: .manual) } }
    Button("Диспетчер задач") { model.coordinator?.taskManager.show() }
    Text("TAIGA выгружает неактивные вкладки и скрытые мини-приложения. Страницы с черновиками, воспроизведением, звонками или фоновыми уведомлениями остаются активными.").font(.caption).foregroundStyle(.secondary)
    if model.preferences.sleepMinutes > 0 {
     Text("При нехватке памяти macOS неактивные вкладки могут засыпать раньше.").font(.caption).foregroundStyle(.secondary)
    }
   }
  case .search:
   Section("Адресная строка") {
    Picker("Поисковая система", selection: Binding(get: { searchSelection }, set: { value in searchSelection = value; model.selectSearchEngine(value) })) {
     Text("Яндекс").tag("yandex"); Text("Google").tag("google"); Text("DuckDuckGo").tag("duckduckgo")
     if searchSelection == "custom" { Text("Другая поисковая система").tag("custom") }
    }
    Text("Используется, когда ты вводишь поисковый запрос вместо адреса сайта.").font(.caption).foregroundStyle(.secondary)
    Toggle("Показывать локальные подсказки", isOn: $model.preferences.localSuggestions)
    Text("Подсказки ищутся только в данных текущего профиля на этом Mac.").font(.caption).foregroundStyle(.secondary)
    coreLink("Дополнительные параметры поиска", "searchEngines", "slider.horizontal.3")
   }
   if !AppConfiguration.isPrivate { AddressShortcutSettings(model: model) }
   Section("Поисковые системы") { NativeSearchEnginesView(model: model) }
  case .sites:
   Section("Поведение сайтов по умолчанию") { SiteDefaultsView(model: model) }
   Section("Исключения и устройства") {
    coreLink("Все разрешения сайтов", "content", "slider.horizontal.3")
    coreLink("Камера", "content/camera", "camera")
    coreLink("Микрофон", "content/microphone", "mic")
    coreLink("Уведомления", "content/notifications", "bell")
    coreLink("Местоположение", "content/location", "location")
    coreLink("Всплывающие окна", "content/popups", "macwindow.on.rectangle")
   }
   if !AppConfiguration.isPrivate {
    Section("Открытие внешних приложений") { AppLinksView(model: model) }
   }
   Section("Содержимое") {
    coreLink("JavaScript", "content/javascript", "curlybraces")
    coreLink("Изображения", "content/images", "photo")
    coreLink("Звук", "content/sound", "speaker.wave.2")
    coreLink("PDF-документы", "content/pdfDocuments", "doc.richtext")
    coreLink("Данные и разрешения всех сайтов", "content/all", "externaldrive")
   }
  case .privacy:
   Section("Защита от опасных сайтов") {
    let protection = model.threatProtection
    Toggle("Блокировать домены из списка угроз", isOn: Binding(get: { protection.enabled }, set: protection.setEnabled))
     .disabled(!protection.canChange)
    Text("TAIGA скачивает список HaGeZi и сверяет адреса сайтов на Mac.").font(.caption).foregroundStyle(.secondary)
    if protection.enabled {
     if let date = protection.lastUpdated {
      LabeledContent("Доменов в списке", value: protection.count.formatted())
      LabeledContent("Последняя загрузка", value: date.formatted(date: .abbreviated, time: .shortened))
     } else { Text("Список угроз ещё не загружен.").foregroundStyle(.secondary) }
     if protection.updateFailed { Text("Не удалось обновить список угроз.").foregroundStyle(.secondary) }
     if protection.canRefresh {
      Button(protection.updating ? "Загружается список…" : "Обновить список") { protection.refresh() }
       .disabled(protection.updating)
     }
    }
   }
   Section("Пароли Apple") {
    if !AppConfiguration.isDedicatedAgent {
     Text("⌥⌘P открывает приложение «Пароли». Подтверди доступ в macOS, затем скопируй нужный пароль и вставь его в поле входа.")
    }
    Button("Открыть приложение «Пароли»") { model.coordinator?.openApplePasswordsAction() }
    if model.profile == "personal" {
     Button("Подключить расширение «Пароли iCloud»") {
      connectingPasswords = true; message = ""
      Task { defer { connectingPasswords = false }; do { try await model.connectApplePasswords(); message = "Расширение подключено. Открой его для подтверждения Apple." } catch { message = error.localizedDescription } }
     }.disabled(connectingPasswords || !model.extensionsReady)
     Text("Расширение предлагает пароли для открытого сайта. После ⌘Q и нового запуска оно запрашивает код Apple. Чтобы сохранить сеанс расширения, закрой окно красной кнопкой или скрой TAIGA через ⌘H.").font(.caption).foregroundStyle(.secondary)
     if connectingPasswords { ProgressView().controlSize(.small) }
     if !message.isEmpty { Text(message).font(.callout) }
    }
   }
   Section("Данные сайтов") {
    coreLink("Очистить историю и данные сайтов…", "clearBrowserData", "trash")
    coreLink("Сторонние cookie", "cookies", "hand.raised")
    coreLink("Данные, сохранённые сайтами", "content/all", "externaldrive")
    Button("Открыть окно инкогнито") { model.coordinator?.privateWindowAction() }
   }
   Section("Приватность TAIGA") { Text("Собственная аналитическая статистика TAIGA отключена. Настройки открытых сайтов и расширений управляются отдельно.").font(.callout) }
  case .downloads:
   Section("Файлы") {
    Button("Показать загрузки") { model.coordinator?.showDownloads() }
    DownloadSettingsView(model: model)
    PagePreferencesView(model: model)
    coreLink("Дополнительные параметры загрузки", "downloads", "gearshape")
    coreLink("Автоматическое скачивание нескольких файлов", "content/automaticDownloads", "arrow.down.doc")
    coreLink("Открытие PDF в браузере", "content/pdfDocuments", "doc.richtext")
   }
  case .translation:
   Section("Языки сайтов") { PagePreferencesView(model: model, languages: true) }
   Section("Перевод сайтов") {
    Toggle("Автоматически переводить страницы на русский", isOn: $model.preferences.autoTranslate)
    TranslationRulesImportButton(model: model)
    Link("Языки перевода macOS…", destination: URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension?translation")!)
    coreLink("Предпочитаемые языки сайтов", "languages", "globe")
   }
   if !model.pageTranslationExcludedSites.isEmpty {
    Section("Сайты без автоперевода") {
     ForEach(model.pageTranslationExcludedSites.sorted(), id: \.self) { site in
      LabeledContent {
       Button("Убрать из исключений") { Task { await model.setPageTranslationExcluded(false, for: site) } }
      } label: { Text(site).lineLimit(1).help(site) }
     }
    }
   }
   Section("Перевод видео") {
    Button("Настройки перевода текущего видео…") { model.settingsWindow?.orderOut(nil); model.showVideoTranslation() }
    Text("Перевод запускается вручную на странице видео. Для живых голосов используется аккаунт Яндекса.").font(.caption).foregroundStyle(.secondary)
   }
   if let editor = model.coordinator?.textEditor { TextToolsSettingsView(controller: editor) }
  case .extensions:
   Section("Расширения") {
    ExtensionPackageControls(model: model)
    Button("Управление расширениями") { openInternal(BrowserAddress.extensionManager) }
    Button("Перенести включённые из Яндекса") { Task { await model.importExtensions() } }
    Button("Установить распакованное расширение…") { model.chooseExtension() }
   }
  case .data:
   Section("Перенос") {
    SessionImportButton(model: model)
    HistoryImportButton(model: model)
    StartTileImportButton(model: model)
    SiteZoomImportButton(model: model)
    Button("Закладки и импорт") { model.coordinator?.showBookmarks() }
   }
   Section("Текущие данные") {
    Button("История") { openInternal("taiga://history/") }
    Button("Закладки") { model.coordinator?.showBookmarks() }
    Button("Загрузки") { model.coordinator?.showDownloads() }
    if let error = model.sessionStoreError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
   }
  case .developer:
   Section("Текущая страница") {
    Button("Открыть инструменты разработчика") { model.settingsWindow?.orderOut(nil); model.commandAction(4) }
    Button("Показать исходный HTML") { model.showPageSource(); model.settingsWindow?.orderOut(nil) }
    Text("HTML и CSS, Console, Network, отладка JavaScript, хранилища и адаптивный режим доступны в окне инструментов.").font(.caption).foregroundStyle(.secondary)
   }
   Section("Инструменты") {
    Button("Проверка расширений") { openInternal(BrowserAddress.extensionManager) }
    Button("Дополнительные параметры") { openInternal("taiga://flags/") }
   }
  case .agent:
   Section("Боковая панель") {
    AssistantPicker(model: model)
    Button("Открыть панель \(model.miniApps.assistant.title)") {
     model.settingsWindow?.orderOut(nil)
     do { try model.openAssistant(onRight: true) } catch { model.status = error.localizedDescription }
    }
   }
   Section("Свой сервис") {
    AssistantSiteForm(model: model).id(model.profile)
   }
   Section("Codex") {
    Text("Codex управляет вкладками и страницами через локальный MCP. Профиль агента хранится отдельно от личного.").font(.callout)
    Button("Переключиться на профиль агента") { model.switchProfile("agent") }
   }
  case .about:
   Section {
    Label("TAIGA", systemImage: "leaf.fill").font(.largeTitle.weight(.semibold))
    Text("Браузер для macOS · Apple Silicon").foregroundStyle(.secondary)
    LabeledContent("Версия", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0")
    LabeledContent("Сборка", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
    Button("Лицензии компонентов") { openInternal("taiga://credits/") }
   }
  }
 }
 private func coreLink(_ title: String, _ path: String, _ symbol: String) -> some View {
  Button { openInternal("taiga://settings/" + path) } label: {
   HStack { Label(title, systemImage: symbol); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
  }.buttonStyle(.plain)
 }
 private func openInternal(_ address: String) { model.newTab(address); model.settingsWindow?.orderOut(nil) }
 private func setDefaultBrowser() {
  NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "https") { error in
   Task { @MainActor in
    if let error { message = error.localizedDescription; return }
    NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http") { error in
     Task { @MainActor in message = error?.localizedDescription ?? "TAIGA выбрана браузером по умолчанию." }
    }
   }
  }
 }
}
