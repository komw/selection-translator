#!/bin/bash
# Run in Terminal.app. This script does not launch the app or download model weights.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT/ModelHelper"
if [[ "$(uname -m)" != arm64 ]]; then
  printf 'The native MLX helper requires Apple Silicon. API mode remains available on Intel.\n' >&2
  exit 2
fi
mkdir -p .build/xcode .build/packages .build/cache .build/module-cache
printf 'Building native MLX helper (dependencies may take several minutes).\n'
printf 'No model weights will be downloaded.\nLog: %s/.build/helper-build.log\n\n' "$PWD"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
xcodebuild -scheme MLXEngine -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$PWD/.build/xcode" \
  -clonedSourcePackagesDirPath "$PWD/.build/packages" \
  -packageCachePath "$PWD/.build/cache" \
  -disablePackageRepositoryCache \
  CODE_SIGNING_ALLOWED=NO build 2>&1 | tee .build/helper-build.log
printf '\nBuild completed. The helper is not installed or launched automatically.\n'
printf 'Expected executable: %s/.build/xcode/Build/Products/Release/MLXEngine\n' "$PWD"
