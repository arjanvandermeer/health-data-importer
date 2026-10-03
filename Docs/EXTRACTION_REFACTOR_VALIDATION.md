# Shared extraction validation — September 2026

> Historical review/checkpoint evidence, not current setup instructions or release approval.
> See [current project status](PROJECT_STATUS.md) and the README for implemented behavior.
> Later work introduced shared source-candidate extraction, XLSX support, and user-owned models;
> statements below describe their original checkpoint and are preserved as evidence.

This records work on the integration branch for #165–#169. It is not a release
approval. XLSX remains disabled (#166). Completeness handling and client authentication remain outstanding at this checkpoint.

## Deterministic checks

- XLSX regression tests first failed against the original import boundary, then
  passed for mixed-case extensions, CLI processing, picker/share entry points,
  and retention of existing spreadsheet archives. Full quality gate passed.
- Production-path adversarial source tests reproduced false readiness and write
  planning. The shared verifier now rejects fabricated/missing quotes, wrong
  values/units/metrics, unknown tokens, and numeric substring substitutions.
  Both provider configurations retain a valid control; all 16 combinations pass.
- Source verification retains original value/unit and source position separately
  from canonical HealthKit conversions. Narrative, composite, unfamiliar, and
  flattened PDF metadata cases have deterministic regression coverage.
- Both adapters decode into one shared response object. Identity and HealthKit
  validation use that object. The raw response remains separate for diagnostics.
- The default model request asks for metadata and classifications of unresolved
  candidate IDs. Source code owns candidate values/units. Tests verify that a
  classification cannot change a known measurement or invent a source ID.
- The latest full `COVERAGE_DIFF_BASE=origin/main ./scripts/quality-gate.sh`
  passed, including the unsigned iOS simulator build, governed corpora, Worker
  and reviewer tests, credential scanning, and diff checks. Coverage: lines
  93.68%, functions 89.99%, regions 87.96%; changed lines 96.07% (220/229).
  No thresholds or governed expected fixtures were changed.

## Live comparison protocol and results

The predeclared corpus is the repository's normal and out-of-range synthetic
health reports. Each comparison uses two runs per document/provider. No personal
documents are used. Failures remain recorded even when later code changes fix
them. Times below are total test durations, not per-request latency estimates.

| Stage | Result | Total duration |
| --- | --- | --- |
| Original Apple prompt | All four Apple calls preserved required measurements and exact evidence, but included labels in clinician/organization names. OpenRouter was unavailable because the isolated worktree lacked configuration. | 48.917 s |
| OpenRouter baseline after connecting existing local configuration | Three of four calls reported untraceable eGFR evidence. No required measurement omissions were reported. | 19.265 s |
| Shorter Apple prompt alone | Same metadata-label failures in all four calls; measurements remained intact. Prompt wording alone did not fix the defect. | 47.137 s |
| Diagnostic OpenRouter capture, one run per document | eGFR evidence was correct in both calls; one organization name was omitted. This was diagnostic evidence of variability, not a replacement for the failed baseline. | 8.834 s |
| Initial shared metadata handling | Flattened PDF columns and narrative mentions of “clinician” exposed metadata-boundary defects. OpenRouter also omitted or misplaced unit tokens for eGFR, platelets, and white blood cells. | 66.971 s |
| Shared candidate-classification request | Both providers preserved measurement values/units and source evidence, with no reported measurement changes; Apple clinician-name failures remained. | 57.332 s |
| Raw Apple adapter migration | All four comparison reports exposed the same source-boundary bug: patient names included the adjacent report-ID field. Fixed with an offline regression against the source PDF. | 61.833 s |
| Shared contract after source-boundary fixes | All eight calls passed: both providers, both synthetic documents, two runs each. No metadata mismatches, required omissions, changed measurements, or source-traceability failures were reported. | 63.325 s |

The clinician failure was subsequently reproduced offline on the exact PDF text
and fixed by distinguishing field labels from narrative prose. Candidate
classification replaces asking a model to copy numeric/unit tokens. The common
default system prompt is about 1,754 characters, compared with the original 2,299
character Apple prompt; the old larger OpenRouter schema-example prompt and
duplicated measurement-line block were removed. Size alone is not acceptance.

Live result capture can be enabled with `LIVE_MODEL_OUTPUT_DIRECTORY`; it writes
only the synthetic corpus's normalized JSON results. Raw adapter responses are
also retained separately by the production pipeline. The final comparison after the raw Apple adapter migration passed all eight calls. Earlier failures remain recorded above.

## Remaining checks and limitations

- The quality gate does not run signed-device or iOS UI tests. No signed-device
  authentication validation or production deployment has been performed.
- Per-observation dates and repeated source occurrences now use source offsets (#167). Missing/ambiguous dates are rejected; unusual layouts with several competing dates on one measurement line remain conservatively rejected.
- Completeness warnings and immutable preparation remain part of #169.
- Retired Apple-only repair/encoding helpers have been removed. Their duplicate
  unit/source checks now run through shared production regressions. Fabricated
  quotes and wrong units deliberately fail verification rather than being repaired.
  Combined-value/missing-unit recovery, metadata/identifier scrubbing, source
  pinning, stale internal warnings, semantic aliases, status/value separation,
  and null/raw-response preservation retain explicit tests. The generated DTO
  test now checks FoundationModels' actual generated-content representation
  instead of the retired handwritten encoder. No governed fixtures were changed.
- No merge or issue closure is justified by this checkpoint alone.

## Source-date checkpoint (#167)

The production regression first reproduced the global-date overwrite, date-blind
occurrence collapse, unknown-date inheritance, and birth-date fallback. The fix
associates each source occurrence with its row or preceding date heading, records
the original date text and offsets, and disables document-date fallback for new
validated measurements. The HealthKit planner also rejects absent observation
dates. Repeated values remain distinct, and source occurrence identity survives
saved-result parsing and determines retry identity.

The intentionally changed tests now require repeated candidate rows to survive,
individual dates to remain unchanged by summary-date rewriting, and missing-date
HealthKit writes to fail. No governed corpus fixture was modified. Production
regressions cover 13 scenarios across both provider configurations, including
competing dates, invalid dates, same-day repeated values, and identical values
with known and unknown dates. Additional tests cover forged model dates/evidence,
duplicate source claims, serialization, composite value spelling and named dates.

Twelve synthetic live calls passed: two runs of both existing corpus documents
with both providers (eight calls, 68.235 seconds) plus two runs of a new three-row
multi-date document with both providers (four calls, 24.786 seconds; tests ran
concurrently). The new document retained two identical values on distinct dates
and left an explicitly unknown date unset. These tests do not establish support
for arbitrary tabular layouts or enable XLSX. The final source-order correction
is covered by an offline production regression; it does not use model dates to
choose between identical occurrences.

The final full `./scripts/quality-gate.sh` passed after the source-order fix,
including the iOS simulator build. Whole-branch coverage checked against
`origin/main`: lines 93.78%, functions 90.15%, regions 88.30%, changed lines
96.44% (298/309). Live tests remain opt-in in the offline gate and were run
separately as recorded above. Signed-device, UI interaction, and production
deployment checks have not been performed at this checkpoint.

## Completeness and preparation work (#169)

All app imports now prepare first. The optional Before Analysis setting only
controls a pause for complete input. A single generic deadline helper preserves
prompt cancellation/timeout return and ignores late completions; security-scoped
access remains paired. The production path prepares the provider request and an
immutable detokenization map once. A captured HTTP-request regression verifies
that preview and execution use the same payload and resolved prompt even after
the prompt file changes. Changing configuration requires preparation again.

The budget regressions first demonstrated that both measured and fallback Apple
budgets silently selected sections until the request fit. They now expect the
intentional new behavior: reject the complete oversized input before analysis.
The retired Apple-only character-compression helper was removed. Generic source
compression/provenance tests remain, while the fallback test now checks the
actual complete-request estimator. The large-source traceability regression
still checks original offsets and now also requires import to reject omitted
content. Whitespace-only normalization is explicitly harmless. No governed
fixture or coverage threshold was changed.

Real synthetic PDF tests cover readable pages on either side of a non-text page,
all-non-text input, exact missing page numbers, zero generation before consent,
and persisted warning/date/source data. Workflow tests cover both intermediate
settings, forced partial review with automatic import otherwise enabled,
settings toggles, explicit acceptance, cancellation and no duplicate archival.
Missing-page coverage is encoded in processed output and read by Documents and
Summary; it is independent of per-observation validation status.

The approved Figma frames 126:237, 126:277, 126:317 and 126:357 were re-read with
SwiftUI design context. Existing screens and semantic colors are reused. Full
width recovery buttons, explicit readable-page analysis, available-result
acceptance and local-original preview are wired into the existing navigation.
The final full `COVERAGE_DIFF_BASE=origin/main ./scripts/quality-gate.sh`
passed, including warnings-as-errors, all offline tests, iOS simulator build,
Worker coverage, governance, credential scan and diff hygiene. Whole-branch
coverage: lines 93.90%, functions 90.51%, regions 88.41%, changed lines 94.81%
(457/482). No coverage or mutation thresholds were reduced.

Repeated opt-in live validation passed all 12 calls across Apple Foundation
Models and OpenRouter: eight provider-parity calls and four multi-date calls.
These are non-deterministic samples, not a guarantee for arbitrary documents.
The iOS interaction test exercised four completeness/recovery scenarios in
light, dark and accessibility5 text (12 cases) and passed. Screenshots were
exported and inspected; that review caught and corrected a misleading Ready
badge and wrapped accessibility filters. The final simulator rerun passed.

Local evidence logs: `/private/tmp/hdi-completeness-release-quality.log`,
`/private/tmp/hdi-completeness-live.log`, and
`/private/tmp/hdi-completeness-ui-final.xcresult`. Live tests are opt-in in the
offline gate and were executed separately. Signed-device checks and production
deployment were not performed. PDF coverage reports text availability; it cannot
distinguish a scanned page from an intentionally blank page, and does not claim
OCR support. Oversized inputs fail visibly rather than being silently shortened.

Mutation execution was unavailable as documented in `QUALITY.md`: no reviewed,
immutable runner artifact is pinned. Its 40% threshold was not changed. Signed
iCloud store/retrieve/delete remains a manual physical-device release check and
was not performed. The matching acceptance scenarios are recorded in
`Features/source-dates-and-completeness.feature` and
`Features/unsupported-spreadsheets.feature`.

## Review follow-up: original-document access

The automated review identified a repeat-preview resource leak. The new
`DocumentPreviewAccess` owner closes any prior scope before acquiring another;
the UI closes it on dismissal/disappearance. A regression first failed with six
assertions against the original behavior, then passed for repeated same-file
preview, replacement, denied access and repeated dismissal.

The archive finding was checked against the live dependency chain:
`CloudKitImportArchiveCoordinator.archive` calls `store.store`, while duplicate
checking calls `store.assertNotDuplicate`. Both use `makeProtectedStagingCopy`,
which already reacquires and releases source access around the copy. New tests
exercise the actual view model and store/coordinator with a recording database
for manual and automatic acceptance. They prove access is active during every
copy, preparation has already released its scope, all four acquisitions/releases
balance, and the archived bytes match. No extra long-lived scope was added.
Focused regression command `swift test --filter
'replacingOrRepeatingOriginalPreview|archiveReacquiresSourceAccess'` passed both
tests (three cases). Live extraction behavior is unchanged by this follow-up;
the previously recorded 30-call five-repetition run remains applicable.

The follow-up full `COVERAGE_DIFF_BASE=origin/main ./scripts/quality-gate.sh`
passed, including the iOS build. Coverage: 93.94% lines, 90.56% functions, 88.53%
regions, 94.07% changed lines (460/489). The simulator recovery test rerun passed
all 12 cases. Logs: `/private/tmp/hdi-review-followup-quality.log` and
`/private/tmp/hdi-review-followup-ui.xcresult`. Signed-device and mutation checks
remain unavailable as noted above. No thresholds or fixtures were changed.
