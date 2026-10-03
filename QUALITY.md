# Quality system

## Authoritative local gate

Run:

```bash
./scripts/quality-gate.sh
```

It treats warnings as errors, runs the Swift suite with coverage, enforces
coverage thresholds, runs Worker and OpenRouter PR reviewer tests, scans tracked
files for credentials, checks diff whitespace, and runs the complete iOS UI test
scheme once on an available iPhone simulator. The newest installed iOS runtime
is selected, with stable device-name/identifier ordering; `IOS_TEST_TEMPLATE_ID`
can select a specific available iPhone as the template. A missing runtime fails
the gate. Each run creates a fresh simulator with that device type/runtime and
deletes only its own simulator on exit, preventing another checkout from
replacing its app or test runner.

Simulator tests use local ad-hoc signing to preserve the app’s CloudKit
entitlements; no distribution certificate is required. Disabling signing makes
CloudKit trap during startup and is not a valid substitute. Existing production
root tests run against the real app, including unavailable-account handling.
Failures propagate to the required `PR quality` status without automatic retries.
The structured result must contain passed tests with no skips or expected failures;
an empty or partially executed suite also fails the gate.

Results are retained under `.build/quality-artifacts/ios-tests.*/results.xcresult`
or `QUALITY_ARTIFACTS_DIR`. Apple PR and main workflows upload them even when a
test fails, retaining artifacts for 14 days. These results contain synthetic UI
test fixtures and screenshots. Device-only integration checks remain separate.

Set `QUALITY_SKIP_IOS=1` only when Xcode is unavailable. Any handoff must report
that the iOS check was skipped.

## Current required metrics

| Metric | Required |
| --- | ---: |
| Overall Swift line / function / region coverage | 75% / 70% / 60% |
| Changed executable Swift line coverage | 90% |
| `HealthDataImporterEngine.swift` line / function / region | 85% / 70% / 80% |
| `DocumentTokenizer.swift` line / function / region | 90% / 90% / 90% |
| `HealthKitValidation.swift` line / function / region | 75% / 80% / 65% |
| `PromptInjectionValidator.swift` line / function / region | 90% / 90% / 80% |
| `ImportedFileStore.swift` line / function / region | 80% / 80% / 70% |
| Compiler warnings | 0 |
| Credential findings | 0 |
| Worker tests | 100% passing |
| Worker production line / function / branch coverage | 100% / 100% / 95% |
| Golden corpus acceptance precision / recall | 100% / 100% |
| Golden corpus false acceptance / rejection | 0 / 0 |
| Golden corpus unsupported classification / traceability | 100% / 100% |
| Complete iOS simulator UI suite | 100% passing |
| Mutation score | 40% |

Thresholds represent the measured baseline and may only move upward unless an
explicitly approved architectural change makes a metric inapplicable.

The non-personal `TestCorpus/v1` suite runs offline as part of `swift test` and
therefore the quality gate and CI. Any expectation change requires a written
manifest explanation and a `TestCorpus/CHANGELOG.md` entry.

## Behavior specifications

Human-readable acceptance scenarios live under `Features/`. Matching executable
tests live under `Tests/HealthDataImporterTests/`. A behavioral change must
update both the scenario and its executable regression test.

The central extraction invariant is:

> Every extracted numeric value and unit must be traceable to exact source text.

## Live-model canary

`.github/workflows/live-model-canary.yml` runs repeated real extractions nightly
and on demand. Its `providers` input accepts `openrouter`, `apple-foundation`, or
both. OpenRouter uses the `OPENROUTER_GITHUBPR_APIKEY` repository secret; Apple
Foundation requires a compatible runner with the system model available. Both
providers consume the same manifest under `TestCorpus/provider-parity/` and the
test prints per-provider and pairwise differences.

When OpenRouter is selected, the workflow also preserves the full sample
regressions, including exact preservation of `122/78` and its source snippet.
The normal offline suite reports live tests as disabled with a reason. The live
workflow prints `RUNNING` or `SKIPPED` for each provider and fails when selected
credentials or model availability are missing; missing configuration must never
become a successful skip.

The optional `suite=full-matrix` dispatch runs the additional multiple-date,
all-hosted-model report, and 30-row workbook checks through
`scripts/run-live-validation-matrix.sh`. It requires OpenRouter, validates a
predeclared count from 1 through 10, and applies that count to each suite. Use
five repetitions for release evidence. A failed suite does not stop the other
suites, failures are never retried or replaced, and the job fails if any suite
fails or its log cannot be retained. Synthetic-only logs and a suite exit-status
summary are retained for 14 days. The inference step has a 110-minute deadline,
leaving ten minutes within the job limit to upload partial evidence on timeout.
A timeout remains a failed, incomplete matrix. This does not run Apple Foundation or change
the scheduled canary's scope.

## Mutation testing

Mutation execution is currently unavailable. The former workflow installed and
trusted a moving third-party Homebrew tap, so installation and the schedule are
disabled until an exact reviewed artifact and digest are pinned and the runner
is isolated. Dispatching `.github/workflows/mutation.yml` deliberately fails
with this reason instead of producing a false green check.

`scripts/check-mutation-score.mjs` remains the report contract for a future
pinned runner. It keeps assertion/test failures separate from infrastructure
crashes and timeouts, fails on infrastructure crashes, enforces the 40% score,
and writes `mutation-survivors.md` with actionable file/line entries. When a
pinned runner is restored, JSON, HTML, and survivor Markdown must be uploaded by
an action pinned to a full commit SHA.

## Skipped and unavailable checks

- Live-model tests are explicitly reported as disabled during normal offline
  runs. They are non-deterministic and only execute when
  `LIVE_MODEL_REGRESSION_TESTS=1`. Select providers with
  `LIVE_MODEL_PROVIDERS=openrouter,apple-foundation`.
- Mutation execution is unavailable for the security reason above.
- `QUALITY_SKIP_IOS=1` prints an explicit skip and is allowed only when Xcode is
  unavailable; handoffs must repeat that skip.
- Signed-device iCloud validation remains a manual release check because the
  simulator cannot validate the production iCloud container and signing path.

All GitHub Actions are pinned to full commit SHAs, checkout credentials are not
persisted, and workflows declare least-privilege permissions.

## Pull-request and release procedure

Configure the `main` branch to require the **Quality gate / quality** status.
The separate **OpenRouter PR review** workflow can submit an automated formal
review after its isolated quality run succeeds. Its setup and security model are
documented in [`Docs/OPENROUTER_PR_REVIEW.md`](Docs/OPENROUTER_PR_REVIEW.md).
Before a release:

1. Run the local quality gate.
2. Confirm the required GitHub check passes.
3. Run the live-model canary with at least five repetitions.
4. Review the latest mutation report and surviving mutations.
5. Test iCloud store, retrieve, and delete on a signed physical device.
6. Confirm the Worker privacy rule preserves unit notation.
7. Record any model, provider, prompt, or schema change in the release notes.
