#!/bin/sh
set +x
set -eu

if [ "${CI_XCODEBUILD_ACTION:-}" != "archive" ] || [ "${CI_XCODEBUILD_EXIT_CODE:-1}" != "0" ]; then
  exit 0
fi

fail() {
  echo "Sentry dSYM upload failed: $1" >&2
  exit 1
}

[ -n "${SENTRY_AUTH_TOKEN:-}" ] || fail "configure secret SENTRY_AUTH_TOKEN in Xcode Cloud."
[ -n "${SENTRY_ORG:-}" ] || fail "configure SENTRY_ORG in Xcode Cloud."
[ -n "${SENTRY_PROJECT:-}" ] || fail "configure SENTRY_PROJECT in Xcode Cloud."
[ -d "${CI_ARCHIVE_PATH:-}" ] || fail "CI_ARCHIVE_PATH is missing."
symbols="$CI_ARCHIVE_PATH/dSYMs"
app_symbols="$symbols/HealthDataImporterIOS.app.dSYM/Contents/Resources/DWARF/HealthDataImporterIOS"
[ -s "$app_symbols" ] || fail "the archive has no app dSYM; enable dwarf-with-dsym for Release."

cli_version=3.7.0
cli_sha256=10ccaaa39e6eee2b52034546f5f617533fdc76c64aa75c3038887045da1a367d
temporary_directory=$(mktemp -d "${TMPDIR:-/tmp}/health-importer-sentry.XXXXXX")
trap 'rm -rf -- "$temporary_directory"' EXIT
trap 'exit 1' HUP INT TERM
cli="$temporary_directory/sentry-cli"

# Download a fixed release without exposing the upload credential to curl.
if ! (unset SENTRY_AUTH_TOKEN; curl --fail --silent --show-error --location \
  --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 180 \
  "https://github.com/getsentry/sentry-cli/releases/download/$cli_version/sentry-cli-Darwin-universal" \
  --output "$cli") >/dev/null 2>&1; then
  fail "could not download the pinned CLI."
fi
if ! (cd "$temporary_directory" && printf '%s  sentry-cli\n' "$cli_sha256" | shasum -a 256 -c -) >/dev/null 2>&1; then
  fail "CLI checksum verification failed."
fi
chmod 700 "$cli"

# A fresh environment prevents local Sentry config, verbose logging, and
# allow-failure overrides from changing the upload contract. CLI output may
# contain provider context, so only fixed status messages reach the build log.
run_cli() {
  env -i PATH="$PATH" HOME="$temporary_directory" \
  HTTPS_PROXY="${HTTPS_PROXY:-}" HTTP_PROXY="${HTTP_PROXY:-}" \
  SENTRY_AUTH_TOKEN="$SENTRY_AUTH_TOKEN" SENTRY_ORG="$SENTRY_ORG" \
  SENTRY_PROJECT="$SENTRY_PROJECT" SENTRY_LOG_LEVEL=error \
  SENTRY_DISABLE_UPDATE_CHECK=true \
    "$cli" --url https://sentry.io "$@" >/dev/null 2>&1
}
if ! run_cli debug-files check --type dsym "$app_symbols"; then
  fail "the app dSYM is invalid or unusable."
fi
if ! run_cli debug-files upload --type dsym --no-sources --wait "$symbols"; then
  fail "upload or server processing failed; check credential scope and Sentry availability."
fi
echo "Sentry dSYM upload and processing completed (CLI $cli_version)."
