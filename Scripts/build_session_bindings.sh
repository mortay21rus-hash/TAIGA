#!/bin/bash
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$#" -gt 1 ]; then
  echo 'Usage: build_session_bindings.sh [output]' >&2
  exit 2
fi
OUTPUT="${1:-$SRC/.build/tools/SessionStorageBindings}"
mkdir -p "$(dirname "$OUTPUT")"
swiftc -O -parse-as-library \
  "$SRC/Sources/Lifecycle.swift" "$SRC/Sources/MemoryPolicy.swift" \
  "$SRC/Sources/Core.swift" "$SRC/Sources/SessionImport.swift" \
  "$SRC/Sources/HistoryImport.swift" "$SRC/Sources/FaviconImage.swift" \
  "$SRC/NativeHelpers/SessionStorageBindings.swift" -o "$OUTPUT"
