#!/bin/bash
# Removes build caches and build outputs. Never touches source, the model
# cache, saved settings or the Keychain:
#   - model snapshots:  ~/Library/Application Support/SelectionTranslator/Models
#                       (delete a model in Settings > Local models instead)
#   - settings:         UserDefaults domain local.selectiontranslator.app
#   - API key:          Keychain ("Selection Translator — API key")
#
# Usage:
#   ./clean.sh                 dist/ + ModelHelper/.build  (default)
#   ./clean.sh --dist          built .app, staging leftovers, /Applications backups
#   ./clean.sh --helper        ModelHelper/.build (helper sources, objects,
#                              the old xcodebuild directory; ~2 GB)
#   ./clean.sh --global        + ~/Library/Caches/org.swift.swiftpm
#                              (shared by ALL SwiftPM projects on this Mac)
#   ./clean.sh --dry-run       show what would be removed, remove nothing
#   ./clean.sh -y              do not ask for confirmation
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"

DIST="$ROOT/dist"
HELPER="$ROOT/ModelHelper/.build"
SWIFTPM_CACHE="$HOME/Library/Caches/org.swift.swiftpm"

dry=0
assume_yes=0
declare -a FILTER=()
declare -a TARGETS=()
declare -a PRESENT=()

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

for arg in "$@"; do
  case "$arg" in
    --dist) FILTER+=("dist") ;;
    --helper) FILTER+=("helper") ;;
    --global) FILTER+=("global") ;;
    --dry-run) dry=1 ;;
    -y|--yes) assume_yes=1 ;;
    -h|--help) usage 0 ;;
    *) usage 1 ;;
  esac
done
if (( ${#FILTER[@]} == 0 )); then FILTER=(dist helper); fi
for name in "${FILTER[@]}"; do
  case "$name" in
    dist) if [[ -d "$DIST" ]]; then TARGETS+=("$DIST"); fi ;;
    helper) if [[ -d "$HELPER" ]]; then TARGETS+=("$HELPER"); fi ;;
    global) if [[ -d "$SWIFTPM_CACHE" ]]; then TARGETS+=("$SWIFTPM_CACHE"); fi ;;
  esac
done

for t in "${TARGETS[@]:-}"; do
  if [[ -n "$t" ]]; then PRESENT+=("$t"); fi
done

if (( ${#PRESENT[@]} == 0 )); then
  printf 'Everything is already clean.\n'
  exit 0
fi

printf 'Remove the following (%d path(s)):\n' "${#PRESENT[@]}"
for t in "${PRESENT[@]}"; do
  printf '  %-8s %s\n' "$(du -sh "$t" 2>/dev/null | cut -f1)" "$t"
done
printf 'Source, model cache, settings and the Keychain are never touched.\n'

if (( dry )); then
  printf '\nDry run — nothing was removed.\n'
  exit 0
fi
if (( ! assume_yes )); then
  printf 'Remove? [y/N] '
  read -r answer
  case "$answer" in
    y|Y|yes|YES) ;;
    *) printf 'Aborted — nothing was removed.\n'; exit 0 ;;
  esac
fi

for t in "${PRESENT[@]}"; do
  # Defense in depth: refuse anything outside this project (or the SwiftPM cache).
  if [[ "$t" != "$ROOT"/* && "$t" != "$HOME/Library/Caches/org.swift.swiftpm"* ]]; then
    printf 'Refusing to remove an unexpected path: %s\n' "$t" >&2
    exit 1
  fi
  rm -rf -- "$t"
  printf 'Removed %s\n' "$t"
done

printf '\nClean. Next: ./build-all.sh'
if [[ -n "$(printf '%s\n' "${PRESENT[@]}" | grep -c ModelHelper)" ]]; then
  printf ' (the helper re-clones its source dependencies, so the first rebuild takes longer).'
fi
printf '\n'
