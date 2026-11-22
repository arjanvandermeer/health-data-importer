# Quality system

## Authoritative local gate

Run:

```bash
./scripts/quality-gate.sh
```

All change-sensitive checks share one validated ancestor commit. On a feature
branch the default is its merge base with `origin/main`. When validating main,
set `QUALITY_DIFF_BASE` to the baseline before the complete change set (CI uses
the push's before SHA). Missing history, invalid references, and inconsistent
legacy `COVERAGE_DIFF_BASE`, `CORPUS_DIFF_BASE`, or `PARITY_DIFF_BASE` overrides
fail closed. There is no dirty-tree or `HEAD^` fallback. Diff hygiene checks
committed, staged, and unstaged changes separately.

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

For a bounded investigation of one workbook model, manually dispatch
`suite=workbook-only`, `workbook_model=<exact app catalog model ID>`, and
`runs=1` through `10`. This runs only the synthetic thirty-row workbook test
for that model, retaining every outcome without retries or replacements.
Unknown, empty, multiple, or whitespace-padded model IDs fail before inference.
The default full matrix still evaluates every model and explicitly discards an
inherited workbook filter. Scheduled canaries are unchanged.

Before paid diagnostics, record the trial count and approved cost budget in the
issue. Trial counts are bounded, but this runner does not enforce a dollar cap;
use a provider-side spending limit when a hard cap is required. Reported cost
remains unavailable unless separately verified. A passing follow-up does not
erase a historical failure or establish that an intermittent defect is fixed.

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

## Safe hosted failure diagnostics

Unusable chat completions fail before extraction. Offline transport regressions
cover absent choices/messages/content, empty or whitespace-only content, and
`finish_reason=error` even when partial content exists. Live failure reports
contain only allowlisted reason and finish categories; unknown provider strings
become `other`. Provider text, document content, URLs and credentials are not
included. Successful output is preserved verbatim and token-limit handling is
unchanged. There is no automatic retry or model fallback.

This improves evidence for future failures; it does not identify or erase the
Gemini 3.8 Flash workbook failure recorded in run `37128569001` (39/40 passed).
That run did not retain the new metadata and must not be described as fully passing.

## Mutation testing

The manual `Mutation testing` workflow builds a reviewed source archive with
SHA-256 verification, an independently checked dependency lockfile, and
`--force-resolved-versions`. It runs on disposable GitHub-hosted macOS runners,
without repository write permission, persisted checkout credentials or model
secrets. The tool receives a cleared environment and a separate copy of tracked
project files. Local execution uses the same disposable copy and cleared environment.

The initial scope is the five existing critical coverage files, with Muter's four
operators (relational replacement, side-effect removal, logical connector change
and ternary swap). Each file must independently reach **40%**. All offline package
tests run; uncovered mutation points are included rather than filtered out.
This scoped result is not a whole-application mutation score. The older inactive
`.swift-mutation-testing.yml` belongs to the previous installer and is not read
by this runner; broader operator/platform coverage remains follow-up work.

Before project execution, an activation fixture must produce six assertion kills
(including nested blocks and ternary comparisons) and one survivor. This catches a verified upstream defect that discovered
mutations without inserting them. The selected revision and the small
Swift Testing diagnostic, nested-activation and ternary-branch compatibility patch are documented in
[`Docs/MUTATION_RUNNER_REVIEW.md`](Docs/MUTATION_RUNNER_REVIEW.md).

`scripts/adapt-muter-report.mjs` recalculates the score from individual outcomes,
ignoring Muter's crash-inclusive aggregate. `scripts/check-mutation-score.mjs`
keeps assertion/test failures separate from infrastructure crashes and timeouts;
crashes fail the run, while timeouts and uncovered mutations lower the score.
Unknown outcomes, malformed/incomplete/duplicate/out-of-scope reports and
non-finite/below-floor thresholds fail. JSON, escaped HTML, survivor Markdown,
tool provenance and logs are retained for 14 days even when the workflow fails.
Reports are retained when produced; setup failures retain logs without inventing
a score. Survivors require review because equivalent mutations can also survive.
A timed-out or failed runner never becomes a passing score. The job reserves
15 minutes after the mutation step deadline for artifact upload.

Local example (choose a fresh artifact directory):

```sh
python3 scripts/run-mutation-tests.py --file PromptInjectionValidator.swift --artifacts /tmp/hdi-mutation-prompt
```

## Skipped and unavailable checks

- Live-model tests are explicitly reported as disabled during normal offline
  runs. They are non-deterministic and only execute when
  `LIVE_MODEL_REGRESSION_TESTS=1`. Select providers with
  `LIVE_MODEL_PROVIDERS=openrouter,apple-foundation`.
- Mutation execution is manual, uses the explicit five-file/four-operator scope above,
  and is not part of the ordinary offline gate. A passing parser or activation
  self-test is not application mutation evidence.
- `QUALITY_SKIP_IOS=1` prints an explicit skip and is allowed only when Xcode is
  unavailable; handoffs must repeat that skip.
- Signed-device iCloud validation remains a manual release check because the
  simulator cannot validate the production iCloud container and signing path.

All GitHub Actions are pinned to full commit SHAs, checkout credentials are not
persisted, and workflows declare least-privilege permissions.

## Pull-request and release procedure

The active main-branch rules require **PR quality**, resolved review threads,
and at least one approving review. New pushes dismiss stale approvals, and the
latest reviewable push must be approved by someone other than its pusher.
Deletion and force pushes remain prohibited; the active ruleset has no bypass
actors. Do not confuse a successful review workflow with a formal approving
review: provider failures can leave the job green without approving the PR.

For owner-authored PRs, the independent automated reviewer may supply the formal
approval only when GitHub recognizes it as satisfying the rules for the current
head. Otherwise obtain a qualifying independent review; do not lower the review
count or bypass the rules. The maintainer explicitly chose in #267 to leave the
separate administrator-only update ruleset disabled: authorized collaborators
may merge only after the active approval, check and resolved-thread requirements
are satisfied.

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
