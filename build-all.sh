#!/bin/bash
# One-stop build: tests, the arm64 MLX helper, the universal app, packaging,
# the in-bundle Metal self-check, and (if the app is installed in
# /Applications) replacing the installed copy.
#
#   ./build-all.sh
#
# Apple Silicon builds the complete local-model app; Intel builds the
# API-only app (local MLX is unavailable). No model weights are downloaded
# and the network is only needed for the helper's source dependencies.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

APP_NAME="Selection Translator.app"
INSTALLED="/Applications/$APP_NAME"
FAILED=()
declare -a LOG

step() {
  local name="$1"; shift
  printf '\n==> %s\n' "$name"
  if "$@"; then
    LOG+=("ok    $name")
  else
    local rc=$?
    FAILED+=("$name (exit $rc)")
    LOG+=("FAIL  $name (exit $rc)")
  fi
}

summary() {
  printf '\n================ SUMMARY ================\n'
  printf '%s\n' "${LOG[@]}"
  if (( ${#FAILED[@]} == 0 )); then
    printf 'All steps passed.\n'
    if [[ -d "$INSTALLED" ]]; then
      printf 'Installed: %s\n' "$INSTALLED"
    else
      printf 'App: %s\n' "$ROOT/dist/$APP_NAME"
    fi
    cat <<'CHECKLIST'
After the first launch of a newly built copy:
  1. System Settings > Privacy & Security > Accessibility:
     remove the old "Selection Translator" entry and add the new app.
  2. If asked for the API key in Keychain: allow it (or paste it again
     in Settings > API).
  3. Local mode: Settings > Local models > check/download the model
     (Hugging Face, one-time), then choose it and Save.
Launch:
CHECKLIST
    if [[ -d "$INSTALLED" ]]; then
      printf '  open "%s"\n' "$INSTALLED"
    else
      printf '  open "%s"\n' "$ROOT/dist/$APP_NAME"
    fi
    exit 0
  fi
  printf 'Failed steps: %s\n' "${FAILED[*]}"
  exit 1
}

if [[ "$(uname -m)" != arm64 ]]; then
  printf 'Intel Mac: building the API-only app (local MLX requires Apple Silicon).\n'
  step "Self tests" ./test.sh || true
  if (( ${#FAILED[@]} > 0 )); then summary; fi
  step "Universal app (API only)" ./build.sh --universal || summary
  summary
fi

step "Self tests" ./test.sh || summary
step "MLX helper (arm64, swift build)" ./build-helper.sh || summary
step "Universal app + MLX helper + Metal self-check" ./build.sh --universal --with-local-models --self-check || summary

if [[ -d "$INSTALLED" ]]; then
  install_step() {
    local backup="$ROOT/dist/previous-installed.app"
    rm -rf -- "$backup" "$ROOT/dist/.quarantine"
    mv "$INSTALLED" "$backup"
    ditto "$ROOT/dist/$APP_NAME" "$INSTALLED"
    codesign --verify --strict "$INSTALLED"
    printf 'Previous install kept at: %s\n' "$backup"
  }
  step "Replace installed copy in /Applications" install_step
else
  printf '\nNo existing app in /Applications; the build stays in dist/. Move it there on first use if you prefer.\n'
fi
summary
