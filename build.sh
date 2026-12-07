#!/bin/bash
set -euo pipefail
PROJECT="$(cd "$(dirname "$0")" && pwd)"

usage() {
  printf '%s\n' 'Usage: ./build.sh [--universal] [--with-local-models [--self-check]]' \
    'Default: build the API-only app without resolving model dependencies.' \
    '  --universal         Build the parent app for arm64 and x86_64.' \
    '  --with-local-models Build and bundle the arm64 MLX helper (requires Apple Silicon and Xcode with Metal tools).' \
    '  --self-check        Run the bundled, signed helper Metal smoke test before publishing (no weights).'
}

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

ARCHES=("${ARCH:-$(uname -m)}")
WITH_LOCAL_MODELS=0
SELF_CHECK=0
for arg in "$@"; do
  case "$arg" in
    --universal) ARCHES=(arm64 x86_64) ;;
    --with-local-models) WITH_LOCAL_MODELS=1 ;;
    --self-check) SELF_CHECK=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "Unknown option: $arg" ;;
  esac
done
if (( SELF_CHECK && ! WITH_LOCAL_MODELS )); then
  die '--self-check requires --with-local-models.'
fi
if (( WITH_LOCAL_MODELS )); then
  "$PROJECT/build-helper.sh"
fi

BINARIES=()
for TARGET_ARCH in "${ARCHES[@]}"; do
  export ARCH="$TARGET_ARCH"
  source "$PROJECT/scripts/compile-modules.sh"
  xcrun swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library \
    -I "$BUILD_DIR" -L "$BUILD_DIR" -lTranslatorMac -lTranslatorCore \
    "$ROOT"/Sources/SelectionTranslator/*.swift -o "$BUILD_DIR/SelectionTranslator"
  BINARIES+=("$BUILD_DIR/SelectionTranslator")
done
# Assemble a clean app; in particular, an API-only rebuild cannot retain MLX files
# from an earlier build. Leave the previous output alone until verification passes.
DIST="$PROJECT/dist"
APP="$DIST/Selection Translator.app"
[[ ! -L "$DIST" ]] || die "Refusing to build into a symlink: $DIST"
mkdir -p "$DIST"
[[ ! -L "$APP" && ( ! -e "$APP" || -d "$APP" ) ]] || die "Unexpected output path: $APP"
STAGING="$(mktemp -d "$DIST/.selection-translator.XXXXXX")"
STAGED_APP="$STAGING/Selection Translator.app"
PREVIOUS_APP="$STAGING/previous.app"
PUBLISHED=0
cleanup() {
  if [[ -d "$PREVIOUS_APP" ]] && (( ! PUBLISHED )); then
    if [[ -e "$APP" || -L "$APP" ]] || ! mv "$PREVIOUS_APP" "$APP"; then
      printf 'Previous build retained at: %s\n' "$PREVIOUS_APP" >&2
      return
    fi
  fi
  rm -rf -- "$STAGING"
}
trap cleanup EXIT

CONTENTS="$STAGED_APP/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
if [[ ${#BINARIES[@]} == 1 ]]; then
  cp "${BINARIES[0]}" "$CONTENTS/MacOS/SelectionTranslator"
else
  xcrun lipo -create "${BINARIES[@]}" -output "$CONTENTS/MacOS/SelectionTranslator"
fi
cp "$PROJECT/Packaging/Info.plist" "$CONTENTS/Info.plist"
if [[ -d "$PROJECT/Resources" ]]; then cp -R "$PROJECT/Resources/." "$CONTENTS/Resources/"; fi
printf 'APPL????' > "$CONTENTS/PkgInfo"

IDENTITY="${CODE_SIGN_IDENTITY:--}"
sign() {
  if [[ "$IDENTITY" == - ]]; then
    codesign --force --sign - "$1"
  else
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$1"
  fi
}

if (( WITH_LOCAL_MODELS )); then
  PRODUCTS="$(cd "$PROJECT/ModelHelper" && swift build -c release --arch arm64 --scratch-path "$PROJECT/ModelHelper/.build" --disable-sandbox --show-bin-path)"
  [[ -n "$PRODUCTS" ]] || die 'Could not resolve the helper product directory.'
  HELPERS="$CONTENTS/Helpers"
  HELPER="$HELPERS/MLXEngine"
  METAL_BUNDLE=mlx-swift_Cmlx.bundle
  METAL_LIBRARY="$METAL_BUNDLE/Contents/Resources/default.metallib"
  [[ -s "$PRODUCTS/$METAL_LIBRARY" ]] || die "Missing or empty compiled MLX shader library: $PRODUCTS/$METAL_LIBRARY"
  [[ -d "$PRODUCTS/swift-transformers_Hub.bundle" ]] || die 'Missing Swift Transformers Hub resource bundle.'

  mkdir -p "$HELPERS"
  cp "$PRODUCTS/MLXEngine" "$HELPER"
  for bundle in "$PRODUCTS"/*.bundle; do
    name="${bundle##*/}"
    [[ -d "$bundle" && ! -L "$bundle" ]] || die "Unexpected resource bundle: $bundle"
    [[ ! -e "$CONTENTS/Resources/$name" && ! -L "$CONTENTS/Resources/$name" ]] || die "Resource bundle name collision: $name"
    ditto "$bundle" "$CONTENTS/Resources/$name"
    # Keep data in Resources so codesign seals it as data, not nested code.
    # SwiftPM callers can still resolve their bundles beside the executable.
    ln -s "../Resources/$name" "$HELPERS/$name"
  done
  # mlx-swift 0.33.0 checks ../Resources/<bundle>/Contents/Resources/default.metallib
  # relative to the executable (mlx 36969c0, metal/device.cpp: load_default_library).
  [[ -s "$HELPERS/$METAL_LIBRARY" && -s "$HELPERS/../Resources/$METAL_LIBRARY" ]] || die 'Packaged MLX shader library is missing.'
  sign "$HELPER"
  codesign --verify --strict "$HELPER"
fi

sign "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"
if (( SELF_CHECK )); then
  # No inherited tokens, model paths or MLX/DYLD overrides; exercise only local Metal.
  result="$(env -i PATH=/usr/bin:/bin "$HELPER" --self-check)" || die 'Bundled MLX helper could not run its Metal self-check.'
  # The helper also exits zero for a protocol-level error; validate the reply.
  for expected in id:self-check type:ready code:metal-ok; do
    actual="$(printf '%s\n' "$result" | plutil -extract "${expected%%:*}" raw -o - -)" || die "Invalid Metal self-check response: $result"
    [[ "$actual" == "${expected#*:}" ]] || die "Metal self-check failed: $result"
  done
  printf 'Bundled MLX helper Metal self-check passed.\n'
fi

if [[ -d "$APP" ]]; then mv "$APP" "$PREVIOUS_APP"; fi
mv "$STAGED_APP" "$APP"
PUBLISHED=1
printf '\nBuilt: %s\n' "$APP"
