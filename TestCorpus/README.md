# Golden health-document corpus

`v1/manifest.json` is a synthetic, non-personal, versioned corpus. Every
observation records its exact value, unit, source evidence, expected validation
decision, HealthKit key, and canonical value. The Swift test suite executes the
corpus offline and reports acceptance precision/recall, false acceptances,
false rejections, unsupported-classification accuracy, and traceability.

Expectation changes are reviewable behavior changes. Update the manifest's
`expectationChangeExplanation` and add an entry to `CHANGELOG.md` whenever an
expected observation, decision, canonical value, or evidence quote changes.
Do not replace real personal health data into this directory.
