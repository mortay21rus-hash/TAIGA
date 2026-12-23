# Сборка TAIGA

Понадобятся Mac с Apple Silicon, macOS 26 или новее, полный Xcode с macOS SDK, Git и Python 3.11 или новее. Для тестов воспроизведения нужен `ffmpeg`. Сборка нативного движка требует заметного времени и места на диске.

## Движок

Версии CEF, Chromium и depot_tools закреплены в [Vendor/engine-8078-114.json](Vendor/engine-8078-114.json). Сборщик загружает исходники и накладывает [патчи TAIGA](Vendor/).

```bash
python3 Scripts/build_codec_engine.py --work-dir "$PWD/.build/engine" --mode all --jobs 4
```

Сборщик выводит путь к подготовленному SDK. Подставь этот путь в `CEF_ROOT`.

```bash
export CEF_ROOT="/absolute/path/to/taiga-cef-sdk"
export TAIGA_WORK_DIR="$PWD/.build/app"
export TAIGA_APP_OUTPUT="$PWD/.build/TAIGA Development.app"
export TAIGA_BUNDLE_ID=app.taiga.browser.dev
export TAIGA_BUILD_NUMBER=490
/bin/bash Scripts/build.sh
python3 Scripts/accept_engine.py --sdk "$CEF_ROOT" --app "$TAIGA_APP_OUTPUT"
```

Приёмка проверяет соответствие движка исходным патчам, воспроизведение, работу расширений, восстановление сессии и сетевую политику. Для локальной сборки создаётся отдельный сертификат. Файл ключа и рабочий каталог сборщика хранятся на компьютере, где выполняется сборка.

Манифест SDK связывает возможности TAIGA с фактически собранным фреймворком. У штатного SDK CEF набор возможностей отличается, включая политику Google и нативное управление сессией.

## Проверка приватности

После остановки Development можно повторить проверку с двумя локальными сайтами и встроенным фреймом. Нужен собранный движок TAIGA с возможностью `sitePrivacy`.

```bash
python3 Tests/check_site_privacy.py "$TAIGA_APP_OUTPUT"
```

[Скрипт подготовки DMG](Scripts/build_dmg.py) собирает установщик из каталога Installer. Для обновления необходимы возросший номер сборки и тот же сертификат подписи, что у установленного приложения.
