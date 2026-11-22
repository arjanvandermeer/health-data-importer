#!/usr/bin/env bash
set -euo pipefail

matrix_runs="${LIVE_MODEL_RUNS:-5}"
matrix_scope="${LIVE_MATRIX_SCOPE:-full-matrix}"
case "$matrix_scope" in
  full-matrix)
    # Full-matrix evidence must never silently omit catalog members.
    unset LIVE_WORKBOOK_MODEL
    matrix_suites=(liveModelMultipleMeasurementDates liveHostedCatalogRegression liveHostedWorkbookCatalogRegression)
    ;;
  workbook-only)
    if [[ -z "${LIVE_WORKBOOK_MODEL:-}" ]]; then
      echo 'workbook-only requires one exact LIVE_WORKBOOK_MODEL from the app catalog.' >&2
      exit 2
    fi
    matrix_suites=(liveHostedWorkbookCatalogRegression)
    ;;
  *) echo 'LIVE_MATRIX_SCOPE must be full-matrix or workbook-only.' >&2; exit 2 ;;
esac
if [[ ! "$matrix_runs" =~ ^([1-9]|10)$ ]]; then
  echo 'LIVE_MODEL_RUNS must be an integer from 1 through 10.' >&2
  exit 2
fi
if [[ "${LIVE_MODEL_PROVIDERS:-openrouter}" != "openrouter" ]]; then
  echo 'The full hosted matrix requires providers=openrouter; Apple Foundation needs a separate compatible device run.' >&2
  exit 2
fi
matrix_key="${OPENROUTER_API_KEY:-}"
if [[ -z "${matrix_key//[[:space:]]/}" ]]; then
  echo 'OPENROUTER_API_KEY is required for the full hosted matrix.' >&2
  exit 2
fi

export LLM_PROVIDER=openrouter
export LIVE_MODEL_PROVIDERS=openrouter
export LIVE_MODEL_RUNS="$matrix_runs"
export LIVE_HOSTED_CATALOG_RUNS="$matrix_runs"
export LIVE_MODEL_REGRESSION_TESTS=1
export LIVE_HOSTED_CATALOG_TESTS=1
export LIVE_HOSTED_WORKBOOK_TESTS=1
export LIVE_HOSTED_CATALOG_DIAGNOSTICS=0

matrix_artifacts="${LIVE_MATRIX_ARTIFACTS_DIR:-${TMPDIR:-/tmp}/health-data-importer-live-matrix}"
mkdir -p "$matrix_artifacts"
printf 'suite\texit_code\n' > "$matrix_artifacts/summary.tsv"
printf 'Hosted validation %s: %s repetitions; synthetic documents only; no retries or replacement trials.\n' "$matrix_scope" "$matrix_runs"

matrix_failed=0
for matrix_suite in "${matrix_suites[@]}"; do
  echo "RUNNING: $matrix_suite"
  # Preserve every suite outcome and still execute the other predeclared suites.
  set +e
  swift test --filter "$matrix_suite" 2>&1 | tee "$matrix_artifacts/$matrix_suite.log"
  matrix_statuses=("${PIPESTATUS[@]}")
  set -e
  matrix_status="${matrix_statuses[0]}"
  if (( matrix_statuses[1] != 0 )); then
    echo 'Failed to retain live evidence.' >&2
    matrix_failed=1
  fi
  printf '%s\texit %s\n' "$matrix_suite" "$matrix_status" >> "$matrix_artifacts/summary.tsv"
  echo "$matrix_suite: exit $matrix_status"
  if (( matrix_status != 0 )); then matrix_failed=1; fi
done
exit "$matrix_failed"
