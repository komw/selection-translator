#!/bin/bash
set -euo pipefail
export DEBUG=1
source "$(cd "$(dirname "$0")" && pwd)/scripts/compile-modules.sh"
xcrun swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library \
  -I "$BUILD_DIR" -L "$BUILD_DIR" -lTranslatorMac -lTranslatorCore \
  "$ROOT"/Tests/TranslatorSelfTests/*.swift -o "$BUILD_DIR/TranslatorSelfTests"
"$BUILD_DIR/TranslatorSelfTests"
