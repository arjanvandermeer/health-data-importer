# Live provider and release qualification, 2026-11-10

This records a bounded portion of [#296](https://github.com/arjanvandermeer/health-data-importer/issues/296), not full release qualification.
The tested source is main commit `d5e7fd3bed122169a018d6fe7f1639393e211306`.

## Apple Foundation on macOS

Apple Foundation `SystemLanguageModel.default` reported `available` on arm64e
macOS 27.3 (26C5035r). The OS-managed model revision was not exposed. Run the
existing Swift tests with only the Apple provider selected:

```sh
LIVE_APPLE_FOUNDATION_REGRESSION_TESTS=1 \
LIVE_MODEL_PROVIDERS=apple-foundation LIVE_MODEL_RUNS=2 \
swift test --filter 'liveModelProviderParityRegression|liveModelMultipleMeasurementDates'
```

| Synthetic input | Passed / attempts | Evidence |
| --- | ---: | --- |
| Governed `normal-report` PDF | 2 / 2 | No missing or changed expected observations, metadata differences, or traceability findings. |
| Governed `out-of-range-report` PDF | 2 / 2 | No missing or changed expected observations, metadata differences, or traceability findings. BMI, height and weight were rejected in both runs. |
| Generated multiple-date HTML | 2 / 2 | Three source occurrences remained distinct; the two valid measurement dates were preserved and the unknown date did not become valid. |

There were no provider failures, parity blockers, replacement trials, or hosted
calls. Each PDF report listed 15 non-blocking additions relative to the
expectation subset; those are not exact-output equality, nor evidence that all
reported measurements are supported by Apple Health. The normal PDF had no
validation rejections. Both PDF runs also reported the same 11 unsupported
metric labels. No per-call cost was measured; this run used the local model
only. No raw model response was saved. These are two observations per input
on one Mac, not a determinism guarantee or an iPhone/device result.

## Release and device evidence

- GitHub's `HealthDataImporterIOS | Default` status is `success` for the exact
  commit above ([Xcode Cloud build](https://appstoreconnect.apple.com/teams/0d5ba1c6-be9e-4b30-99e7-6e12e6b377be/apps/6806816256/ci/builds/dd76102f-c081-421b-8840-c96e2459a7b8)).
  This confirms the workflow ran and succeeded. It does not confirm TestFlight
  processing or tester availability; neither was verified here.
- The [scheduled live canary](https://github.com/arjanvandermeer/health-data-importer/actions/runs/42748737196)
  did not start a provider test: the GitHub runner reported an account payment
  or spending-limit problem, and the full matrix was skipped. No hosted model
  or authenticated production proxy request was made for this qualification.
  The prior unretried Gemini 3.8 Flash workbook `provider_error` remains open.
- [Sentry Mobile Vitals #170](https://github.com/arjanvandermeer/health-data-importer/issues/170)
  and [separate deletion #208](https://github.com/arjanvandermeer/health-data-importer/issues/208)
  were accepted by the maintainer. [CloudKit staging #259](https://github.com/arjanvandermeer/health-data-importer/issues/259)
  was accepted without physical-device confirmation of locked/unlocked file
  protection and backup exclusion. Do not count that acceptance as a device pass
  or reopen these items solely because main advanced.
- No signed-device HealthKit or Contacts validation was performed. A release
  candidate with a newly changed integration still needs evidence for the
  affected flow. Use a disposable synthetic import and record the build, OS,
  permission decisions and observed results; do not reuse patient data.
