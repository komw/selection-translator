#!/bin/bash
set -euo pipefail
PROJECT="$(cd "$(dirname "$0")" && pwd)"
ARCHES=("${ARCH:-$(uname -m)}")
if [[ "${1:-}" == --universal ]]; then ARCHES=(arm64 x86_64); fi
BINARIES=()
for TARGET_ARCH in "${ARCHES[@]}"; do
  export ARCH="$TARGET_ARCH"
  source "$PROJECT/scripts/compile-modules.sh"
  xcrun swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library \
    -I "$BUILD_DIR" -L "$BUILD_DIR" -lTranslatorMac -lTranslatorCore \
    "$ROOT"/Sources/SelectionTranslator/*.swift -o "$BUILD_DIR/SelectionTranslator"
  BINARIES+=("$BUILD_DIR/SelectionTranslator")
done
APP="$ROOT/dist/Selection Translator.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ ${#BINARIES[@]} == 1 ]]; then
  cp "${BINARIES[0]}" "$APP/Contents/MacOS/SelectionTranslator"
else
  xcrun lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/SelectionTranslator"
fi
cp "$ROOT/Packaging/Info.plist" "$APP/Contents/Info.plist"
if [[ -d "$ROOT/Resources" ]]; then cp -R "$ROOT/Resources/." "$APP/Contents/Resources/"; fi
printf 'APPL????' > "$APP/Contents/PkgInfo"
IDENTITY="${CODE_SIGN_IDENTITY:--}"
if [[ "$IDENTITY" == - ]]; then
  codesign --force --sign - "$APP"
else
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"
printf '\nBuilt: %s\n' "$APP"
