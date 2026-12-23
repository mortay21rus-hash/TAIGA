#!/bin/bash
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
TEST_BUILD="${TAIGA_TEST_BUILD_DIR:-$SRC/.build/tests}"
mkdir -p "$TEST_BUILD"
xcrun clang++ -std=c++20 "$SRC/Tests/PrivacyLinksTests.cc" -o "$TEST_BUILD/privacy-link-tests"
"$TEST_BUILD/privacy-link-tests"

MODEL_SOURCES=(
  "$SRC/Sources/AppConfiguration.swift"
  "$SRC/Sources/Core.swift"
  "$SRC/Sources/CoreSettings.swift"
  "$SRC/Sources/Lifecycle.swift"
  "$SRC/Sources/MemoryPolicy.swift"
  "$SRC/Sources/MemoryFrames.swift"
  "$SRC/Sources/UpdateAuthorization.swift"
  "$SRC/Sources/Shortcuts.swift"
  "$SRC/Sources/EngineCapabilities.swift"
  "$SRC/Sources/ExtensionCodeStore.swift"
  "$SRC/Sources/ExtensionBootstrap.swift"
  "$SRC/Sources/ExtensionPackages.swift"
  "$SRC/Sources/ExtensionPackageInstall.swift"
  "$SRC/Sources/ExtensionActions.swift"
  "$SRC/Sources/ExtensionTarget.swift"
  "$SRC/Sources/BookmarkLibrary.swift"
  "$SRC/Sources/BookmarkInterchange.swift"
  "$SRC/Sources/BookmarkStore.swift"
  "$SRC/Sources/BookmarkFavicons.swift"
  "$SRC/Sources/Bookmarks.swift"
  "$SRC/Sources/SessionImport.swift"
  "$SRC/Sources/SessionImportStore.swift"
  "$SRC/Sources/SessionMigration.swift"
  "$SRC/Sources/HistoryImport.swift"
  "$SRC/Sources/HistoryMigration.swift"
  "$SRC/Sources/WallpaperImage.swift"
  "$SRC/Sources/Preferences.swift"
  "$SRC/Sources/TabStrip.swift"
  "$SRC/Sources/StartTiles.swift"
  "$SRC/Sources/StartTileMigration.swift"
  "$SRC/Sources/SiteZoom.swift"
  "$SRC/Sources/SiteZoomMigration.swift"
  "$SRC/Sources/BrowserHistorySearch.swift"
  "$SRC/Sources/AddressShortcuts.swift"
  "$SRC/Sources/AddressSuggestions.swift"
  "$SRC/Sources/PageElements.swift"
  "$SRC/Sources/Model.swift"
  "$SRC/Sources/TabGroups.swift"
  "$SRC/Sources/MiniApps.swift"
  "$SRC/Sources/BrowserMiniApps.swift"
  "$SRC/Sources/CompactWebPages.swift"
  "$SRC/Sources/FaviconImage.swift"
  "$SRC/Sources/MiniAppFavicons.swift"
  "$SRC/Sources/ChatVoice.swift"
  "$SRC/Sources/TabMemory.swift"
  "$SRC/Sources/FrameMemory.swift"
  "$SRC/Sources/TranslationState.swift"
  "$SRC/Sources/TranslationProtocol.swift"
  "$SRC/Sources/TranslationWorker.swift"
  "$SRC/Sources/TranslationAssetDownload.swift"
  "$SRC/Sources/TranslationPackCache.swift"
  "$SRC/Sources/TranslationRulesImport.swift"
  "$SRC/Sources/ThreatProtection.swift"
  "$SRC/Sources/OfflineTranslation.swift"
  "$SRC/Sources/PageTranslation.swift"
  "$SRC/Sources/FDMRequest.swift"
  "$SRC/Sources/NativeMessaging.swift"
  "$SRC/Sources/Integrations.swift"
  "$SRC/Sources/PanelDesign.swift"
  "$SRC/Sources/BrowserMotion.swift"
  "$SRC/Sources/SpringMenu.swift"
  "$SRC/Sources/MediaControls.swift"
  "$SRC/Sources/SearchEngines.swift"
  "$SRC/Sources/SiteData.swift"
  "$SRC/Sources/SiteDefaultsView.swift"
  "$SRC/Sources/SitePermissionsView.swift"
)
run_model_test() {
  local suite="$1" test_file="$2"
  shift 2
  swiftc -parse-as-library -import-objc-header "$SRC/Sources/Engine.h" "${MODEL_SOURCES[@]}" \
    "$SRC/Tests/ModelTestSupport.swift" "$SRC/Tests/$test_file" "$@" -o "$TEST_BUILD/$suite"
  "$TEST_BUILD/$suite"
}
clang++ -std=c++20 "$SRC/Tests/ExternalProtocolTests.cc" -o "$TEST_BUILD/external-protocol-tests"
"$TEST_BUILD/external-protocol-tests"
cp "$SRC/Resources/memory-activity.js" "$SRC/Resources/video-translation-controls.js" "$TEST_BUILD/"
clang++ -std=c++20 "$SRC/Tests/InstanceLockTests.cc" -o "$TEST_BUILD/instance-lock-tests"
"$TEST_BUILD/instance-lock-tests"
swiftc "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/MemoryPolicy.swift" "$SRC/Sources/MemoryFrames.swift" "$SRC/Sources/Core.swift" "$SRC/Sources/TabStrip.swift" "$SRC/Tests/CoreTests.swift" -o "$TEST_BUILD/core-tests"
"$TEST_BUILD/core-tests"
swiftc -parse-as-library "$SRC/Sources/PageBackdropCoordinates.swift" "$SRC/Tests/PageBackdropCoordinatesTests.swift" -o "$TEST_BUILD/backdrop-coordinates-tests"
"$TEST_BUILD/backdrop-coordinates-tests"
swiftc "$SRC/Sources/Lifecycle.swift" "$SRC/Tests/LifecycleTests.swift" -o "$TEST_BUILD/lifecycle-tests"
swiftc -parse-as-library "$SRC/Sources/MemoryFrames.swift" "$SRC/Tests/MemoryFrameContextsTests.swift" -o "$TEST_BUILD/memory-frame-context-tests"
"$TEST_BUILD/memory-frame-context-tests"
swiftc -parse-as-library "$SRC/Sources/EngineCapabilities.swift" "$SRC/Tests/EngineCapabilitiesTests.swift" -o "$TEST_BUILD/engine-capabilities-tests"
"$TEST_BUILD/engine-capabilities-tests"
swiftc -parse-as-library "$SRC/Sources/MemoryFrames.swift" "$SRC/Tests/MemoryDOMSnapshotTests.swift" -o "$TEST_BUILD/memory-dom-snapshot-tests"
"$TEST_BUILD/memory-dom-snapshot-tests"
"$TEST_BUILD/lifecycle-tests"
run_model_test model-lifecycle-tests ModelLifecycleTests.swift

swiftc -parse-as-library "$SRC/Sources/UpdateAuthorization.swift" "$SRC/Tests/UpdateAuthorizationTests.swift" -o "$TEST_BUILD/update-tests"
"$TEST_BUILD/update-tests"

swiftc -parse-as-library "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/MemoryPolicy.swift" "$SRC/Sources/MemoryFrames.swift" "$SRC/Tests/MemoryPolicyTests.swift" -o "$TEST_BUILD/memory-tests"
"$TEST_BUILD/memory-tests"

swiftc -parse-as-library "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/TranslationState.swift" "$SRC/Tests/TranslationTests.swift" -o "$TEST_BUILD/translation-tests"
"$TEST_BUILD/translation-tests"

swiftc -parse-as-library "$SRC/Sources/TranslationProtocol.swift" "$SRC/Sources/TranslationWorker.swift" "$SRC/Tests/TranslationWorkerTests.swift" -o "$TEST_BUILD/translation-worker-tests"
"$TEST_BUILD/translation-worker-tests"
swiftc -parse-as-library "$SRC/Sources/AppConfiguration.swift" "$SRC/Sources/TranslationPackCache.swift" "$SRC/Tests/TranslationPackCacheTests.swift" -o "$TEST_BUILD/translation-pack-cache-tests"
"$TEST_BUILD/translation-pack-cache-tests"
python3 "$SRC/Tests/check_translation_asset_download.py"

swiftc -parse-as-library "$SRC/Sources/FDMRequest.swift" "$SRC/Tests/FDMBridgeTests.swift" -o "$TEST_BUILD/fdm-tests"
"$TEST_BUILD/fdm-tests"

swiftc -parse-as-library "$SRC/Sources/Shortcuts.swift" "$SRC/Tests/ShortcutTests.swift" -o "$TEST_BUILD/shortcut-tests"
"$TEST_BUILD/shortcut-tests"

run_model_test extension-bootstrap-tests ExtensionBootstrapTests.swift

swiftc -parse-as-library "$SRC/Sources/ExtensionCodeStore.swift" "$SRC/Tests/ExtensionStoreTests.swift" -o "$TEST_BUILD/extension-store-tests"
"$TEST_BUILD/extension-store-tests"

swiftc -parse-as-library "$SRC/Sources/ExtensionCodeStore.swift" "$SRC/Sources/ExtensionPackages.swift" "$SRC/Tests/ExtensionPackageTests.swift" -o "$TEST_BUILD/extension-package-tests"
"$TEST_BUILD/extension-package-tests"

swiftc -parse-as-library "$SRC/Sources/ExtensionTarget.swift" "$SRC/Tests/ExtensionTargetTests.swift" -o "$TEST_BUILD/extension-target-tests"
"$TEST_BUILD/extension-target-tests"

run_model_test bookmark-tests BookmarkProfileTests.swift
python3 -m unittest discover -s "$SRC/Tests" -p 'test_build_output.py'
python3 -m unittest discover -s "$SRC/Tests" -p 'test_bootstrap.py'
python3 -m unittest discover -s "$SRC/Tests" -p 'test_bundle_privacy.py'
python3 -m unittest discover -s "$SRC/Tests" -p 'test_brand_strings.py'

swiftc -parse-as-library "$SRC/Sources/TabStrip.swift" "$SRC/Sources/Preferences.swift" "$SRC/Tests/PreferencesTests.swift" -o "$TEST_BUILD/preferences-tests"
"$TEST_BUILD/preferences-tests"

python3 -m unittest discover -s "$SRC/Tests" -p 'test_engine_*.py'

swiftc -parse-as-library "$SRC/Sources/BookmarkLibrary.swift" "$SRC/Sources/BookmarkInterchange.swift" "$SRC/Tests/BookmarkInterchangeTests.swift" -o "$TEST_BUILD/bookmark-interchange-tests"
"$TEST_BUILD/bookmark-interchange-tests"

swiftc "$SRC/Sources/BookmarkLibrary.swift" "$SRC/Tests/BookmarkLibraryTests.swift" -o "$TEST_BUILD/bookmark-library-tests"
"$TEST_BUILD/bookmark-library-tests"

swiftc "$SRC/Sources/BookmarkLibrary.swift" "$SRC/Sources/BookmarkInterchange.swift" "$SRC/Sources/BookmarkStore.swift" "$SRC/Tests/BookmarkStoreTests.swift" -o "$TEST_BUILD/bookmark-store-tests"
"$TEST_BUILD/bookmark-store-tests"

swiftc "$SRC/Sources/BookmarkLibrary.swift" "$SRC/Sources/BookmarkInterchange.swift" "$SRC/Sources/BookmarkStore.swift" "$SRC/Tests/BookmarkIdentityTests.swift" -o "$TEST_BUILD/bookmark-identity-tests"
"$TEST_BUILD/bookmark-identity-tests"

swiftc -parse-as-library "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/MemoryPolicy.swift" "$SRC/Sources/MemoryFrames.swift" "$SRC/Sources/Core.swift" "$SRC/Sources/SessionImport.swift" "$SRC/Tests/SessionImportFixtures.swift" "$SRC/Tests/SessionImportTests.swift" -o "$TEST_BUILD/session-import-tests"
"$TEST_BUILD/session-import-tests"
swiftc -parse-as-library "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/MemoryPolicy.swift" "$SRC/Sources/MemoryFrames.swift" "$SRC/Sources/Core.swift" "$SRC/Sources/SessionImport.swift" "$SRC/Tests/SessionImportFixtures.swift" "$SRC/Tests/SessionStorageBindingTests.swift" -o "$TEST_BUILD/session-storage-bindings-tests"
"$TEST_BUILD/session-storage-bindings-tests"

swiftc -parse-as-library "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/MemoryPolicy.swift" "$SRC/Sources/MemoryFrames.swift" "$SRC/Sources/Core.swift" "$SRC/Sources/StartTiles.swift" "$SRC/Tests/StartTileImportTests.swift" -o "$TEST_BUILD/start-tile-tests"
"$TEST_BUILD/start-tile-tests"
swiftc -parse-as-library "$SRC/Sources/SiteZoom.swift" "$SRC/Tests/SiteZoomTests.swift" -o "$TEST_BUILD/site-zoom-tests"
"$TEST_BUILD/site-zoom-tests"

run_model_test session-migration-tests SessionMigrationTests.swift "$SRC/Tests/SessionImportFixtures.swift"

swiftc -parse-as-library "$SRC/Sources/HistoryImport.swift" "$SRC/Tests/HistoryImportTests.swift" -o "$TEST_BUILD/history-import-tests"
"$TEST_BUILD/history-import-tests"

run_model_test history-migration-tests HistoryMigrationTests.swift

run_model_test extension-package-install-tests ExtensionPackageInstallTests.swift

swiftc -parse-as-library "$SRC/Sources/StartWeather.swift" "$SRC/Tests/StartWeatherTests.swift" -o "$TEST_BUILD/start-weather-tests"
"$TEST_BUILD/start-weather-tests"

swiftc -parse-as-library "$SRC/Sources/TabStrip.swift" "$SRC/Sources/Preferences.swift" "$SRC/Sources/WallpaperImage.swift" "$SRC/Tests/StartClockContrastTests.swift" -o "$TEST_BUILD/start-clock-contrast-tests"
"$TEST_BUILD/start-clock-contrast-tests"

swiftc -parse-as-library "$SRC/Sources/AppConfiguration.swift" "$SRC/Sources/MiniApps.swift" "$SRC/Tests/MiniAppsTests.swift" -o "$TEST_BUILD/mini-apps-tests"
"$TEST_BUILD/mini-apps-tests"
run_model_test mini-app-model-tests MiniAppModelTests.swift

swiftc -parse-as-library "$SRC/Sources/DownloadProgress.swift" "$SRC/Tests/DownloadProgressTests.swift" -o "$TEST_BUILD/download-progress-tests"
"$TEST_BUILD/download-progress-tests"

node "$SRC/Tests/VOTManualPreferencesTests.mjs"

swiftc -parse-as-library "$SRC/Sources/TextToolsPolicy.swift" "$SRC/Tests/TextToolsPolicyTests.swift" -o "$TEST_BUILD/text-tools-policy-tests"
"$TEST_BUILD/text-tools-policy-tests"
