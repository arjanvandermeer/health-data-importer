# Quality system

## Authoritative local gate

Run:

```bash
./scripts/quality-gate.sh
```

It treats warnings as errors, runs the Swift suite with coverage, enforces
coverage thresholds, runs Worker and OpenRouter PR reviewer tests, scans tracked
files for credentials, checks diff whitespace, and builds the unsigned iOS
simulator target.

Set `QUALITY_SKIP_IOS=1` only when Xcode is unavailable. Any handoff must report
that the iOS check was skipped.

## Current required metrics

| Metric | Required |
| --- | ---: |
| Overall Swift line coverage | 65% |
| `HealthDataImporterEngine.swift` line coverage | 85% |
| `DocumentTokenizer.swift` line coverage | 90% |
| `HealthKitValidation.swift` line coverage | 75% |
| `PromptInjectionValidator.swift` line coverage | 90% |
| `ImportedFileStore.swift` line coverage | 70% |
| Compiler warnings | 0 |
| Credential findings | 0 |
| Worker tests | 100% passing |
| Golden corpus acceptance precision / recall | 100% / 100% |
| Golden corpus false acceptance / rejection | 0 / 0 |
| Golden corpus unsupported classification / traceability | 100% / 100% |
| iOS simulator build | Passing |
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
and on demand. Configure the repository secret `OPENROUTER_API_KEY` to enable it.
The canary requires exact preservation of `122/78` and its source snippet over
every configured run.

## Mutation testing

`.github/workflows/mutation.yml` runs the Swift 6.2-compatible
`swift-mutation-testing` runner weekly and on demand. A bounded baseline using
the relational-operator mutator scored 45.5% (50 killed, 60 survived), so the
initial required score is 40%. The workflow uploads JSON and HTML reports.
Surviving mutants are actionable test gaps; the threshold should be ratcheted
up as those gaps are closed.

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
