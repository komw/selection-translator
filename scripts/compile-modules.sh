#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${ARCH:-$(uname -m)}"
BUILD_DIR="$ROOT/.build/direct/$ARCH"
mkdir -p "$BUILD_DIR/module-cache"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
COMMON=(-sdk "$SDK" -target "$ARCH-apple-macosx13.0" -swift-version 5 -module-cache-path "$BUILD_DIR/module-cache")
OPT=(-O)
if [[ "${DEBUG:-0}" == 1 ]]; then OPT=(-Onone -g); fi
xcrun swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library -emit-library -static -emit-module \
  -module-name TranslatorCore "$ROOT"/Sources/TranslatorCore/*.swift \
  -emit-module-path "$BUILD_DIR/TranslatorCore.swiftmodule" -o "$BUILD_DIR/libTranslatorCore.a"
xcrun swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library -emit-library -static -emit-module \
  -module-name TranslatorMac -I "$BUILD_DIR" -L "$BUILD_DIR" -lTranslatorCore \
  "$ROOT"/Sources/TranslatorMac/*.swift \
  -emit-module-path "$BUILD_DIR/TranslatorMac.swiftmodule" -o "$BUILD_DIR/libTranslatorMac.a"
