# Golden health-document corpus

`v1/manifest.json` is the original synthetic baseline. `v2/manifest.json`
separates each source document, expected truth fixture, and recorded candidate
response so the evaluator never creates model input from its answer key. The
Swift test suite performs occurrence-aware matching and reports precision,
recall, missing, unexpected, duplicate, and mismatched observations, false
acceptances/rejections, unsupported-classification accuracy, and exact source
traceability.

Expectation changes are reviewable behavior changes. For every changed
`v2/expectations/*.expected.json` file, increment that document's
`expectationRevision`, assign a new `expectationChangeID`, append a matching
record to `expectation-changes.json`, update all SHA-256 values, and add the
change ID to `CHANGELOG.md`. `scripts/check-corpus-governance.mjs` compares the
branch to its CI base and fails when any part of that evidence is missing.

Candidate files are recorded, deterministic offline extraction outputs. They
are deliberately independent of expectation files, declare the SHA-256 of the
source they were extracted from, and may be replaced only with
provenance-preserving synthetic outputs. Never place personal health data in
this directory.

`provider-parity/v1/manifest.json` is a separate shared-document suite for
comparing OpenRouter and Apple Foundation. Its offline recordings and golden
difference report run in every quality gate; the same manifest drives opt-in
live provider runs. See `provider-parity/README.md` for its independent
revision, change-record, hash, and changelog rules.
