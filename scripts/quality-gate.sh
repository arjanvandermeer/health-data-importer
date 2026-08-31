#!/usr/bin/env bash
set -euo pipefail

gate_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project_root="${QUALITY_PROJECT_ROOT:-$gate_root}"
cd "$project_root"

temporary_paths=()
cleanup() {
  for path in "${temporary_paths[@]}"; do
    rm -rf -- "$path"
  done
}
trap cleanup EXIT

echo "==> Swift warnings"
swift build -Xswiftc -warnings-as-errors

echo "==> Swift tests and coverage"
swift test --enable-code-coverage
coverage_path="$(swift test --show-codecov-path)"
node "$gate_root/scripts/check-coverage.mjs" "$coverage_path"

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

if [[ "${QUALITY_SKIP_IOS:-0}" != "1" ]]; then
  echo "==> iOS simulator build"
  derived_data="$(mktemp -d "${TMPDIR:-/tmp}/health-data-importer-quality-derived-data.XXXXXX")"
  temporary_paths+=("$derived_data")
  xcodebuild \
    -project iOS/HealthDataImporterIOS.xcodeproj \
    -scheme HealthDataImporterIOS \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$derived_data" \
    CODE_SIGNING_ALLOWED=NO \
    build
else
  echo "SKIPPED: iOS simulator build (QUALITY_SKIP_IOS=1)."
fi

echo "Quality gate passed."
