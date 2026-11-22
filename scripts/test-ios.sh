#!/usr/bin/env bash
set -euo pipefail

gate_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project_root="${1:?project root is required}"
derived_data="${2:?derived data path is required}"

# Fail if no runnable iPhone exists; never turn this into a build-only fallback.
device_configuration="$(xcrun simctl list devices available --json | node "$gate_root/scripts/select-ios-test-device.mjs")"
IFS=$'\t' read -r runtime device_type <<< "$device_configuration"
artifacts_root="${QUALITY_ARTIFACTS_DIR:-$project_root/.build/quality-artifacts}"
mkdir -p "$artifacts_root"
run_artifacts="$(mktemp -d "$artifacts_root/ios-tests.XXXXXX")"
echo "iOS test results: $run_artifacts/results.xcresult"

# An installed test runner is shared within a simulator. Each gate owns a fresh
# device so another checkout cannot replace or terminate its app during a run.
device_id="$(xcrun simctl create "Health Importer quality $(basename "$run_artifacts")" "$device_type" "$runtime")"
cleanup_device() {
  test_status=$?
  xcrun simctl shutdown "$device_id" >/dev/null 2>&1 || true
  if ! xcrun simctl delete "$device_id"; then
    echo "Could not delete the quality gate's isolated simulator: $device_id" >&2
    if (( test_status == 0 )); then test_status=1; fi
  fi
  exit "$test_status"
}
trap cleanup_device EXIT

arguments=(
  -project "$project_root/iOS/HealthDataImporterIOS.xcodeproj"
  -scheme HealthDataImporterIOS
  -destination "platform=iOS Simulator,id=$device_id"
  -derivedDataPath "$derived_data"
  -resultBundlePath "$run_artifacts/results.xcresult"
  -parallel-testing-enabled NO
)
if [[ -n "${XCODE_SOURCE_PACKAGES_PATH:-}" ]]; then
  mkdir -p "$XCODE_SOURCE_PACKAGES_PATH"
  arguments+=(-clonedSourcePackagesDirPath "$XCODE_SOURCE_PACKAGES_PATH")
fi

# Ad-hoc simulator signing needs no distribution certificate and preserves
# CloudKit entitlements. CODE_SIGNING_ALLOWED=NO causes CKContainer to trap.
# Run the complete scheme once. Any test failure propagates to PR quality.
xcodebuild "${arguments[@]}" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- test
xcrun xcresulttool get test-results summary --path "$run_artifacts/results.xcresult" \
  | node "$gate_root/scripts/check-ios-test-results.mjs"
