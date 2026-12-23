import AppKit
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
 case general, appearance, tabs, search, sites, privacy, downloads, translation, extensions, data, developer, agent, about
 var id: Self { self }
 var title: String { BrowserUI.string(originalTitle) }
 private var originalTitle: String {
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
  case .data: "Данные браузера"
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
 var keywords: String { BrowserUI.string(originalKeywords) }
 private var originalKeywords: String {
  switch self {
  case .general: "запуск домашняя восстановление браузер по умолчанию язык интерфейса русский английский language english"
  case .appearance: "тема светлая тёмная цвет цвета цветовая схема палитра фон обои шрифты масштаб боковая панель размытие размывать страницы часы время ширина шрифт прозрачность стекло начертание матовость сутки день ночь рассвет вечер фото сезон зима весна лето осень"
  case .tabs: "вкладки группы ряды перенос сжатие ширина значки фавиконы память экономия процессы cpu сон"
  case .search: "поисковик яндекс google duckduckgo адресная строка"
  case .sites: "камера микрофон геолокация местоположение уведомления звук javascript изображения pdf разрешения внешние приложения"
  case .privacy: "пароли icloud apple touch id autofill автозаполнение куки cookies очистка история данные инкогнито защита фишинг угрозы трекеры слежка реклама отпечаток погода"
  case .downloads: "скачать сохранение папка файлы загрузки pdf"
  case .translation: "языки русский перевод озвучка видео орфография текст"
  case .extensions: "дополнения расширения магазин"
  case .data: "импорт экспорт перенос закладки история данные загрузки плитки масштаб"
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
 @State private var choosingTheme = false
 @State private var extensionImportNote = ""
 @State private var connectingPasswords = false
 @State private var browserMessage = ""
 @State private var passwordMessage = ""
 @State private var searchSelection = "yandex"
 private var shownPages: [SettingsPage] {
  let words = query.split(whereSeparator: { $0.isWhitespace })
  return SettingsPage.allCases.filter { item in
   let index = item.title + " " + item.keywords
   return words.allSatisfy { index.localizedStandardContains(String($0)) }
  }
 }

 var body: some View {
  SettingsChrome(pages: shownPages,
                 page: $page, query: $query, theme: $model.preferences.theme,
                 showColors: { choosingTheme = true }) { content }
  .springSheet(isPresented: $choosingTheme, from: .colors) {
   BrowserThemePicker(model: model) { model.preferences.theme = $0 }
  }
  .onChange(of: model.preferences) { previous, current in
   var otherSettings = previous
   otherSettings.clock = current.clock
   otherSettings.startPageFrost = current.startPageFrost
   otherSettings.clockUsesPageFrost = current.clockUsesPageFrost
   guard otherSettings != current else { return }
   model.preferencesChanged()
   if previous.wallpaper != current.wallpaper || previous.wallpaperPreset != current.wallpaperPreset || previous.wallpaperSeason != current.wallpaperSeason || previous.shade != current.shade { model.coordinator?.refreshWallpaper() }
  }
  .onChange(of: query) { if !shownPages.contains(where: { $0 == page }) { page = shownPages.first } }
  .onAppear { searchSelection = model.currentSearchEngine(); page = SettingsPage(rawValue: model.settingsSection) ?? .general }
  .onChange(of: page) { if let page { model.settingsSection = page.rawValue } }
  .onChange(of: model.profile) { passwordMessage = ""; extensionImportNote = "" }
  .onChange(of: model.settingsRoute) { query = ""; page = SettingsPage(rawValue: model.settingsSection) ?? .general }
  .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in searchSelection = model.currentSearchEngine() }
  .onReceive(NotificationCenter.default.publisher(for: .taigaSearchEnginesChanged)) { _ in searchSelection = model.currentSearchEngine() }
 }
 @AppStorage("TAIGA.fetchStartWeather", store: AppConfiguration.defaults) private var fetchWeather = false
 @AppStorage(BrowserUI.languageKey, store: AppConfiguration.defaults) private var language = "ru"
 private var interfaceLanguage: some View {
  Section("Интерфейс") {
   LabeledContent {
    HStack(spacing: 4) {
     ForEach(["ru", "en"], id: \.self) { code in
      Button {
       language = code
      } label: {
       Text(verbatim: code == "en" ? "English" : "Русский")
        .fontWeight(.medium).padding(.horizontal, 12).frame(height: 27)
        .foregroundStyle(language == code ? Color.white : Color.primary)
        .background(language == code ? Color.accentColor : Color.clear, in: .capsule)
        .contentShape(.capsule)
      }.buttonStyle(.plain).accessibilityIdentifier("settings.language." + code)
       .accessibilityAddTraits(language == code ? .isSelected : [])
     }
    }.padding(3).background(.primary.opacity(0.06), in: .capsule)
   } label: { Label("Язык браузера", systemImage: "globe") }
   if (language == "en") != BrowserUI.english {
    Text(verbatim: language == "en" ? "English will apply the next time you open TAIGA." : "Русский язык включится при следующем запуске TAIGA.")
     .font(.callout).foregroundStyle(.secondary)
   }
  }
 }
 @ViewBuilder private var content: some View {
  switch page ?? .general {
  case .general:
   interfaceLanguage
   Section("Запуск") {
    Toggle(isOn: $model.preferences.restoreSession) {
     Label("Восстанавливать вкладки последнего сеанса", systemImage: "arrow.counterclockwise")
    }
    LabeledContent {
     TextField("Домашняя страница", text: $model.preferences.homePage, prompt: Text("https://example.com"))
      .labelsHidden().frame(maxWidth: 310)
    } label: { Label("Домашняя страница", systemImage: "house") }
    Toggle(isOn: $model.preferences.showHomeButton) {
     Label("Показывать кнопку домашней страницы", systemImage: "rectangle.topthird.inset.filled")
    }
   }
   Section {
    HStack(spacing: 14) {
     Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
     VStack(alignment: .leading, spacing: 5) {
      Text("Браузер по умолчанию").font(.system(size: 17, weight: .semibold))
      Text("Открывать ссылки из других приложений в TAIGA.").font(.callout).fixedSize(horizontal: false, vertical: true)
     }
     Spacer(minLength: 0)
     Button("Выбрать TAIGA…") { setDefaultBrowser() }
      .buttonStyle(.glass).controlSize(.large).fixedSize()
      .accessibilityLabel("Сделать TAIGA браузером по умолчанию")
    }
    if !browserMessage.isEmpty { Text(browserMessage).font(.callout) }
   }
  case .appearance:
   Section("Оформление") {
    Button { choosingTheme = true } label: {
     HStack(spacing: 12) {
      ThemeSample(theme: model.preferences.theme, size: 44)
      VStack(alignment: .leading, spacing: 3) {
       Text("Цветовая схема").fontWeight(.medium)
       Text(model.preferences.theme.title).font(.callout).foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      Image(systemName: "chevron.right").font(.callout.bold()).foregroundStyle(.secondary)
     }.contentShape(.rect)
    }.buttonStyle(.plain).motionTarget(.colors).accessibilityIdentifier("settings.theme.choose")
    VStack(alignment: .leading, spacing: 4) {
     Toggle("Размывать фон панелей", isOn: $model.preferences.blurPanels)
     Text("Верхняя и боковая панели подстраиваются под цвета страницы. Без размытия их цвет зависит от темы.")
      .font(.callout).foregroundStyle(.primary.opacity(0.78)).fixedSize(horizontal: false, vertical: true)
    }
    Toggle("Показывать панель закладок", isOn: $model.preferences.showBookmarks)
    Toggle("Вкладки слева", isOn: $model.preferences.sidebar)
    Toggle("Панель мини-приложений", isOn: Binding(get: { model.miniApps.showRail }, set: { value in
     var next = model.miniApps; next.showRail = value
     do { try model.saveMiniApps(next) } catch { model.status = error.localizedDescription }
    }))
   }
   Section("Новая вкладка") {
    StartWallpaperPicker(model: model)
    StartFrostControl(model: model)
    Slider(value: $model.preferences.shade, in: 0...0.55) { Text("Затемнение фона") }
   }
   Section("Часы на новой вкладке") {
    ClockPreview(model: model)
    ClockControls(model: model)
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
    Picker("После переноса на новый ряд", selection: $model.preferences.tabWrapMode) {
     Text("Расширять вкладки").tag(TabWrapMode.expand)
     Text("Только значки").tag(TabWrapMode.compact)
    }
    Text("В верхней панели вкладки сначала сужаются до значков. Когда места не хватает, выбранный режим применяется ко всем рядам. Одновременно видны два ряда, остальные доступны при прокрутке.")
     .font(.callout).foregroundStyle(.primary.opacity(0.78)).fixedSize(horizontal: false, vertical: true)
    Toggle("Восстанавливать последнюю сессию при запуске", isOn: $model.preferences.restoreSession)
    Button("Открыть последнюю закрытую вкладку") { model.reopenClosedTab() }
   }
   Section("Экономия памяти") {
    Picker("Экономить память после бездействия", selection: $model.preferences.sleepMinutes) { Text("Никогда").tag(0); Text("Через 5 минут").tag(5); Text("Через 15 минут").tag(15); Text("Через 30 минут").tag(30) }
    Button("Освободить память сейчас") { Task { _ = await model.trimMemory(trigger: .manual) } }
    Button("Диспетчер задач") { model.coordinator?.taskManager.show() }
    Text("TAIGA выгружает неактивные вкладки и скрытые мини-приложения. Страницы с черновиками, воспроизведением, звонками или фоновыми уведомлениями остаются активными.").font(.callout).foregroundStyle(.primary.opacity(0.78))
    if model.preferences.sleepMinutes > 0 {
     Text("При нехватке памяти macOS неактивные вкладки могут засыпать раньше.").font(.callout).foregroundStyle(.primary.opacity(0.78))
    }
   }
  case .search:
   Section("Адресная строка") {
    Picker("Поисковая система", selection: Binding(get: { searchSelection }, set: { value in searchSelection = value; model.selectSearchEngine(value) })) {
     Text("Яндекс").tag("yandex"); Text("Google").tag("google"); Text("DuckDuckGo").tag("duckduckgo")
     if searchSelection == "custom" { Text("Другая поисковая система").tag("custom") }
    }
    Text("Используется, когда ты вводишь поисковый запрос вместо адреса сайта.").font(.callout).foregroundStyle(.primary.opacity(0.78))
    Toggle("Показывать локальные подсказки", isOn: $model.preferences.localSuggestions)
    Text("Подсказки ищутся только в данных текущего профиля на этом Mac.").font(.callout).foregroundStyle(.primary.opacity(0.78))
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
   Section("Защита от слежки") {
    let trackers = model.trackerProtection
    Text("TAIGA блокирует сторонние cookie и известные счётчики, убирает рекламные метки из ссылок и меняет цифровой отпечаток для разных сайтов.")
     .font(.callout).foregroundStyle(.secondary)
    Toggle("Дополнительный список рекламы и трекеров", isOn: Binding(get: { trackers.enabled }, set: trackers.setEnabled))
     .disabled(!trackers.canChange)
    if trackers.enabled {
     if trackers.count > 0 {
      LabeledContent("Доменов в HaGeZi Multi LIGHT", value: trackers.count.formatted())
     } else { Text("Пока действуют встроенные правила.").foregroundStyle(.secondary) }
     if trackers.updateFailed { Text("Не удалось обновить список трекеров.").foregroundStyle(.secondary) }
     if trackers.canRefresh {
      Button(trackers.updating ? "Загрузка…" : "Обновить список трекеров") { trackers.refresh() }
       .disabled(trackers.updating)
     }
    }
    Text("Списки проверяются на Mac. Дополнительный российский корневой сертификат действует только для сайтов в зонах .ru и .рф.")
     .font(.callout).foregroundStyle(.secondary)
   }
   Section("Погода на новой вкладке") {
    Toggle("Загружать температуру автоматически", isOn: $fetchWeather).disabled(AppConfiguration.isPrivate)
    Text("Яндекс Погода определяет регион по IP. В приватных окнах автоматическая загрузка выключена.")
     .font(.callout).foregroundStyle(.secondary)
   }
   Section("Защита от опасных сайтов") {
    let protection = model.threatProtection
    Toggle("Блокировать домены из списка угроз", isOn: Binding(get: { protection.enabled }, set: protection.setEnabled))
     .disabled(!protection.canChange)
    Text("TAIGA скачивает список HaGeZi и сверяет адреса сайтов на Mac.").font(.callout).foregroundStyle(.primary.opacity(0.78))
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
      connectingPasswords = true; passwordMessage = ""
      Task { defer { connectingPasswords = false }; do { try await model.connectApplePasswords(); passwordMessage = "Расширение подключено. Открой его для подтверждения Apple." } catch { passwordMessage = error.localizedDescription } }
     }.disabled(connectingPasswords || !model.extensionsReady)
     Text("Расширение предлагает пароли для открытого сайта. После ⌘Q и нового запуска оно запрашивает код Apple. Чтобы сохранить сеанс расширения, закрой окно красной кнопкой или скрой TAIGA через ⌘H.").font(.callout).foregroundStyle(.primary.opacity(0.78))
     if connectingPasswords { ProgressView().controlSize(.small) }
     if !passwordMessage.isEmpty { Text(passwordMessage).font(.callout) }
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
   interfaceLanguage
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
    Button("Настройки перевода текущего видео…") { model.settingsWindow?.hideBrowserPanel(); model.showVideoTranslation() }
    Text("Перевод запускается вручную на странице видео. Для живых голосов используется аккаунт Яндекса.").font(.callout).foregroundStyle(.primary.opacity(0.78))
   }
   if let editor = model.coordinator?.textEditor { TextToolsSettingsView(controller: editor) }
  case .extensions:
   Section("Установка и обновления") {
    ExtensionPackageControls(model: model)
    Button("Управление расширениями") { openInternal(BrowserAddress.extensionManager) }
    Button("Импортировать расширения из профиля…") {
     model.chooseImportSource("Выберите папку профиля с файлом Secure Preferences. TAIGA добавит включённые расширения Manifest V3 при следующем запуске.", folder: true) { source in
      extensionImportNote = "Импорт расширений…"
      Task {
       await model.importExtensions(from: source)
       extensionImportNote = model.status
      }
     }
    }.disabled(AppConfiguration.isPrivate || model.extensionsLoading || model.isTransitioning)
    if !extensionImportNote.isEmpty { Text(extensionImportNote).font(.callout).foregroundStyle(.primary.opacity(0.78)) }
    Button("Установить распакованное расширение…") { model.chooseExtension() }
   }
  case .data:
   Section("Импорт из файлов") {
    SessionImportButton(model: model)
    HistoryImportButton(model: model)
    StartTileImportButton(model: model)
    SiteZoomImportButton(model: model)
    Button("Импорт и экспорт закладок…") { model.coordinator?.showBookmarks() }
   }
   Section("Текущие данные") {
    Button("История") { openInternal("taiga://history/") }
    Button("Закладки") { model.coordinator?.showBookmarks() }
    Button("Загрузки") { model.coordinator?.showDownloads() }
    if let error = model.sessionStoreError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
   }
  case .developer:
   Section("Текущая страница") {
    Button("Открыть инструменты разработчика") { model.settingsWindow?.hideBrowserPanel(); model.commandAction(4) }
    Button("Показать исходный HTML") { model.showPageSource(); model.settingsWindow?.hideBrowserPanel() }
    Text("HTML и CSS, Console, Network, отладка JavaScript, хранилища и адаптивный режим доступны в окне инструментов.").font(.callout).foregroundStyle(.primary.opacity(0.78))
   }
   Section("Инструменты") {
    Button("Проверка расширений") { openInternal(BrowserAddress.extensionManager) }
    Button("Дополнительные параметры") { openInternal("taiga://flags/") }
   }
  case .agent:
   Section("Боковая панель") {
    AssistantPicker(model: model)
    Button("Открыть панель \(model.miniApps.assistant.title)") {
     model.settingsWindow?.hideBrowserPanel()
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
    HStack(spacing: 16) {
     Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80).accessibilityHidden(true)
     VStack(alignment: .leading, spacing: 5) {
      Text(AppConfiguration.isDedicatedAgent ? "TAIGA Agent" : "TAIGA").font(.largeTitle.bold())
      Text("Браузер для macOS · Apple Silicon").font(.callout)
     }
    }
    LabeledContent("Версия", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0")
    LabeledContent("Сборка", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
    Button("Лицензии компонентов") { openInternal("taiga://credits/") }
   }
  }
 }
 private func coreLink(_ title: String, _ path: String, _ symbol: String) -> some View {
  Button { openInternal("taiga://settings/" + path) } label: {
   HStack { Label(BrowserUI.string(title), systemImage: symbol); Spacer(); Image(systemName: "chevron.right").font(.callout).foregroundStyle(.primary.opacity(0.78)) }.contentShape(.rect)
  }.buttonStyle(.plain)
 }
 private func openInternal(_ address: String) { model.newTab(address); model.settingsWindow?.hideBrowserPanel() }
 private func setDefaultBrowser() {
  NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "https") { error in
   Task { @MainActor in
    if let error { browserMessage = error.localizedDescription; return }
    NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http") { error in
     Task { @MainActor in browserMessage = error?.localizedDescription ?? BrowserUI.string("TAIGA выбрана браузером по умолчанию.") }
    }
   }
  }
 }
}

extension BrowserModel {
 func chooseImportSource(_ message: String, folder: Bool = false, action: @escaping (URL) -> Void) {
  guard let window = settingsWindow, !AppConfiguration.isPrivate else { return }
  let panel = NSOpenPanel()
  panel.title = BrowserUI.string("Импорт данных")
  panel.message = message
  panel.canChooseDirectories = folder
  panel.canChooseFiles = !folder
  panel.allowsMultipleSelection = false
  let owner = profile
  panel.beginSheetModal(for: window) { response in
   guard response == .OK, let source = panel.url, self.profile == owner, !self.isTransitioning, !self.closing else { return }
   action(source)
  }
 }
}
