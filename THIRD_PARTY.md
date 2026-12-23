# Сторонние компоненты

- CEF, Chromium и их зависимости сохраняют исходные лицензии. Версии указаны в [манифесте движка](Vendor/engine-8078-114.json). Лицензия CEF есть в [исходниках TAIGA](Resources/CEF-LICENSE.txt). Остальные уведомления поставляются с движком и доступны в Chromium по адресу `chrome://credits`.
- TAIGA использует код FFmpeg по LGPL 2.1 или более поздней версии. [Исходники использованной версии FFmpeg](https://chromium.googlesource.com/chromium/third_party/ffmpeg/+/9db86ce5b5b454dfc96c435f9f0723012980c37f/) закреплены в зависимостях Chromium. Собрать движок с изменениями в библиотеке можно по [общей инструкции](BUILDING.md).
- Озвучивание видео основано на [Voice Over Translation](https://github.com/ilyhalight/voice-over-translation). В комплекте есть [лицензия](Resources/VOT/LICENSE) и [описание изменений](Vendor/README.md).
- Уведомления для [Readability](Resources/readability-NOTICE.txt) и [локального перевода](Resources/OfflineTranslation/NOTICES.txt) входят в репозиторий.
- [Значки веб-сервисов](Resources/MiniApps/NOTICE.md) обозначают соответствующие сайты. Права на эти знаки принадлежат их владельцам.
- Для локальной проверки доменов браузер загружает [HaGeZi DNS Blocklists](https://github.com/hagezi/dns-blocklists) Multi LIGHT и Threat Intelligence Feeds mini. [Условия использования списков](https://github.com/hagezi/dns-blocklists/blob/main/LICENSE).
- Публичный [Russian Trusted Root CA](https://gu-st.ru/content/lending/russian_trusted_root_ca_pem.crt) встроен в приложение. [Область доверия](PRIVACY.md#сертификаты-https).
