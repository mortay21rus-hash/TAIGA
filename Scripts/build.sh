#!/bin/bash
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TAIGA_WORK_DIR:-$SRC/.build}"
CEF="${CEF_ROOT:-$WORK/deps/cef_binary_156.0.15+gcf671c0+chromium-156.0.8078.80_macosarm64_minimal}"
BUILD="$WORK/app-build"
DEFAULT_APP="$SRC/../TAIGA.app"
if [ "${TAIGA_BUNDLE_ID:-}" = "app.taiga.browser.agent" ]; then
  DEFAULT_APP="$SRC/../TAIGA Agent.app"
fi
APP="${TAIGA_APP_OUTPUT:-$DEFAULT_APP}"
if [ -f "$APP/Contents/MacOS/TAIGA" ] && /usr/sbin/lsof -t "$APP/Contents/MacOS/TAIGA" >/dev/null 2>&1; then
  printf 'TAIGA is running from %s. Build to a new staging bundle and authorize the update before replacing it.\n' "$APP" >&2
  exit 1
fi
python3 "$SRC/Scripts/check_build_output.py" --app "$APP" --bundle-id "${TAIGA_BUNDLE_ID:-app.taiga.browser}"
WRAPPER="$(python3 "$SRC/Scripts/bootstrap.py" "$WORK" "$CEF")"
SIGNING_DIR="${TAIGA_SIGNING_DIR:-$WORK/signing}"
python3 "$SRC/Scripts/signing_identity.py" "$SIGNING_DIR" > "$WORK/signing-build.json"
SIGN_CERT=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["identity"])' "$WORK/signing-build.json")
SIGN_KEYCHAIN=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["keychain"])' "$WORK/signing-build.json")
trap '/usr/bin/security lock-keychain "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true' EXIT
SIGN=(/usr/bin/codesign --force --sign "$SIGN_CERT" --keychain "$SIGN_KEYCHAIN" --timestamp=none)
mkdir -p "$BUILD" "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
# Compiler diagnostics and assertion strings use portable paths in the release.
CLANG_PATHS=(-ffile-prefix-map="$SRC=/taiga/source" -ffile-prefix-map="$CEF=/taiga/cef" -ffile-prefix-map="$WORK=/taiga/build")
SWIFT_PATHS=(-file-prefix-map "$SRC=/taiga/source" -file-prefix-map "$CEF=/taiga/cef" -file-prefix-map "$WORK=/taiga/build" -file-compilation-dir /taiga/source)
xcrun clang++ "${CLANG_PATHS[@]}" -std=c++20 -fobjc-arc -mmacosx-version-min=26.0 -DCEF_USE_SANDBOX -I"$CEF" -I"$SRC/Sources" -c "$SRC/Sources/Engine.mm" -o "$BUILD/Engine.o"
xcrun clang++ "${CLANG_PATHS[@]}" -std=c++20 -fobjc-arc -mmacosx-version-min=26.0 -I"$SRC/Sources" -c "$SRC/Sources/KeychainUpdate.mm" -o "$BUILD/KeychainUpdate.o"
xcrun swiftc "${SWIFT_PATHS[@]}" -parse-as-library -O -target arm64-apple-macosx26.0 "$SRC/Sources/FDMRequest.swift" "$SRC/NativeHelpers/FDMBridge.swift" -framework Security -o "$BUILD/TAIGA FDM Bridge"
xcrun swiftc "${SWIFT_PATHS[@]}" -parse-as-library -O -target arm64-apple-macosx26.0 "$SRC/Sources/TranslationProtocol.swift" "$SRC/NativeHelpers/PageTranslation.swift" -o "$BUILD/TAIGA Translation"
xcrun swiftc "${SWIFT_PATHS[@]}" -parse-as-library -O -target arm64-apple-macosx26.0 "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/MemoryPolicy.swift" "$SRC/Sources/Core.swift" "$SRC/Sources/SessionImport.swift" "$SRC/Sources/HistoryImport.swift" "$SRC/Sources/FaviconImage.swift" "$SRC/NativeHelpers/SessionStorageBindings.swift" -o "$BUILD/TAIGA Session Codec"
xcrun swiftc "${SWIFT_PATHS[@]}" -parse-as-library -O -target arm64-apple-macosx26.0 "$SRC/NativeHelpers/WindowActivation.swift" -o "$BUILD/TAIGA Activation"
SWIFT=("$SRC"/Sources/*.swift)
if [[ "${TAIGA_TEST_START_INPUT:-0}" == 1 ]]; then
  [[ "${TAIGA_BUNDLE_ID:-}" == app.taiga.browser.dev ]] || { echo "Start-page input tests require Development." >&2; exit 1; }
  SWIFT+=(-D TAIGA_TEST_START_INPUT "$SRC/Tests/fixtures/StartInteractionInput.swift")
fi
xcrun swiftc "${SWIFT_PATHS[@]}" -parse-as-library -O -target arm64-apple-macosx26.0 -import-objc-header "$SRC/Sources/Engine.h" "${SWIFT[@]}" "$BUILD/Engine.o" "$BUILD/KeychainUpdate.o" "$WRAPPER" -o "$APP/Contents/MacOS/TAIGA" -Xlinker -rpath -Xlinker /usr/lib/swift -lc++ -framework Cocoa -framework Security -framework AudioToolbox
# A different SDK may switch between flat and versioned framework layouts.
# Merging them leaves stale files/symlinks and creates an unsigned ambiguous bundle.
python3 - "$APP/Contents/Frameworks/Chromium Embedded Framework.framework" <<'PY'
from pathlib import Path
import shutil
import sys
framework = Path(sys.argv[1])
if framework.is_symlink() or (framework.exists() and not framework.is_dir()):
    raise SystemExit('The generated framework destination must be an ordinary directory')
if framework.exists():
    shutil.rmtree(framework)
PY
ditto "$CEF/Release/Chromium Embedded Framework.framework" "$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
xcrun clang++ "${CLANG_PATHS[@]}" -std=c++20 -DCEF_USE_SANDBOX -mmacosx-version-min=26.0 -I"$CEF" "$SRC/Sources/Helper.cc" "$WRAPPER" -framework Cocoa -framework Security -o "$BUILD/TAIGA Helper"
python3 "$SRC/Scripts/bundle.py" "$APP" "$BUILD" "$SRC" "$CEF"
# Sign nested binaries first; retain framework sandbox metadata.
find "$APP/Contents/Frameworks/Chromium Embedded Framework.framework" -type f \( -name '*.dylib' -o -name 'Chromium Embedded Framework' \) -exec "${SIGN[@]}" {} \;
"${SIGN[@]}" "$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
for SUFFIX in '' ' (Alerts)' ' (GPU)' ' (Renderer)' ' (Plugin)'; do "${SIGN[@]}" --entitlements "$SRC/Resources/helper.entitlements" "$APP/Contents/Frameworks/TAIGA Helper$SUFFIX.app"; done
"${SIGN[@]}" "$APP/Contents/Helpers/TAIGA FDM Bridge"
"${SIGN[@]}" "$APP/Contents/Helpers/TAIGA Translation"
"${SIGN[@]}" "$APP/Contents/Helpers/TAIGA Session Codec"
"${SIGN[@]}" "$APP/Contents/Helpers/TAIGA Activation"
"${SIGN[@]}" "$APP"
printf 'Built %s\n' "$APP"
