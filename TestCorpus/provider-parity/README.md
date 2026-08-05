# Provider parity corpus

This corpus drives both deterministic offline parity tests and opt-in live model
runs. Each document names one reviewed expectation and recorded outputs for
OpenRouter and Apple Foundation. The generated golden report captures metadata,
observation, validation, and source-traceability differences.

Recordings are test data, not proof of current live provider behavior. Live runs
use the same document manifest and print current provider differences.

Changes to an expectation, recording, or golden report require all of:

1. increment `goldenRevision` in `v1/manifest.json`;
2. set a new `changeID`;
3. append an immutable entry to `changes` with a meaningful explanation;
4. update every affected SHA-256 value;
5. add the change identifier and explanation to `CHANGELOG.md`.
