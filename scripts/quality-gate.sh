#!/usr/bin/env bash
set -euo pipefail

gate_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project_root="${QUALITY_PROJECT_ROOT:-$gate_root}"
quality_scope="${QUALITY_SCOPE:-all}"
cd "$project_root"

temporary_paths=()
cleanup() {
  if (( ${#temporary_paths[@]} > 0 )); then
    for path in "${temporary_paths[@]}"; do
      rm -rf -- "$path"
    done
  fi
}
trap cleanup EXIT

run_apple_checks() {
  swift_scratch="$(mktemp -d "${TMPDIR:-/tmp}/health-data-importer-swift-scratch.XXXXXX")"
  temporary_paths+=("$swift_scratch")
  export CLANG_MODULE_CACHE_PATH="$swift_scratch/clang-module-cache"
  export SWIFTPM_MODULECACHE_OVERRIDE="$swift_scratch/swiftpm-module-cache"
  mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"

  echo "==> Swift warnings"
  swift build --scratch-path "$swift_scratch" -Xswiftc -warnings-as-errors

  echo "==> Swift tests and coverage"
  swift test --scratch-path "$swift_scratch" --enable-code-coverage
  coverage_path="$(swift test --scratch-path "$swift_scratch" --show-codecov-path)"
  node "$gate_root/scripts/check-coverage.mjs" "$coverage_path"

  if [[ "${QUALITY_SKIP_IOS:-0}" != "1" ]]; then
    echo "==> iOS simulator build"
    derived_data="$(mktemp -d "${TMPDIR:-/tmp}/health-data-importer-quality-derived-data.XXXXXX")"
    temporary_paths+=("$derived_data")
    xcodebuild_arguments=(
      -project iOS/HealthDataImporterIOS.xcodeproj
      -scheme HealthDataImporterIOS
      -destination 'generic/platform=iOS Simulator'
      -derivedDataPath "$derived_data"
    )
    if [[ -n "${XCODE_SOURCE_PACKAGES_PATH:-}" ]]; then
      mkdir -p "$XCODE_SOURCE_PACKAGES_PATH"
      xcodebuild_arguments+=(
        -clonedSourcePackagesDirPath "$XCODE_SOURCE_PACKAGES_PATH"
      )
    fi
    xcodebuild \
      "${xcodebuild_arguments[@]}" \
      CODE_SIGNING_ALLOWED=NO \
      build
  else
    echo "SKIPPED: iOS simulator build (QUALITY_SKIP_IOS=1)."
  fi
}

run_portable_checks() {
  echo "==> Quality metric script tests"
  node --test "$gate_root"/scripts/*.test.mjs

  echo "==> Corpus expectation governance"
  node "$gate_root/scripts/check-corpus-governance.mjs"

  echo "==> Provider parity golden governance"
  node "$gate_root/scripts/check-provider-parity-governance.mjs"

  echo "==> Cloudflare Worker tests"
  npm --prefix Backend/openrouter-worker test

  echo "==> OpenRouter PR reviewer tests"
  npm --prefix "$gate_root/Tools/openrouter-pr-review" test

  echo "==> Credential scan"
  bash "$gate_root/scripts/credential-scan.sh"

  echo "==> Diff hygiene"
  git diff --check
}

case "$quality_scope" in
  all)
    run_apple_checks
    run_portable_checks
    ;;
  apple)
    run_apple_checks
    ;;
  portable)
    run_portable_checks
    ;;
  *)
    echo "Unknown QUALITY_SCOPE '$quality_scope'; expected all, apple, or portable." >&2
    exit 2
    ;;
esac

echo "Quality gate passed ($quality_scope)."
