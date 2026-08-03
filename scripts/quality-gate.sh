#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

echo "==> Swift warnings"
swift build -Xswiftc -warnings-as-errors

echo "==> Swift tests and coverage"
swift test --enable-code-coverage
coverage_path="$(swift test --show-codecov-path)"
node scripts/check-coverage.mjs "$coverage_path"

echo "==> Cloudflare Worker tests"
npm --prefix Backend/openrouter-worker test

echo "==> Credential scan"
bash scripts/credential-scan.sh

echo "==> Diff hygiene"
git diff --check

if [[ "${QUALITY_SKIP_IOS:-0}" != "1" ]]; then
  echo "==> iOS unit and UI tests"
  derived_data="${TMPDIR:-/tmp}/health-data-importer-quality-derived-data"
  ios_simulator_id="$(xcrun simctl list devices available -j | node scripts/select-ios-simulator.mjs)"
  xcodebuild \
    -project iOS/HealthDataImporterIOS.xcodeproj \
    -scheme HealthDataImporterIOS \
    -destination "platform=iOS Simulator,id=${ios_simulator_id}" \
    -derivedDataPath "$derived_data" \
    -parallel-testing-enabled NO \
    test
fi

echo "Quality gate passed."
