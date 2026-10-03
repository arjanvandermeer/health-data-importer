# Backlog pointers

GitHub issues are the maintained backlog. Do not treat this file as a second task queue.
See [current project status](Docs/PROJECT_STATUS.md) for the dated implementation baseline.

- [#102](https://github.com/arjanvandermeer/health-data-importer/issues/102): enforce native UI tests and harden release configuration.
- [#159](https://github.com/arjanvandermeer/health-data-importer/issues/159): hosted extraction reliability, including live authentication and repeated corpus evidence.
- [#168](https://github.com/arjanvandermeer/health-data-importer/issues/168): verified proxy authentication before public distribution.
- [#178](https://github.com/arjanvandermeer/health-data-importer/issues/178): remaining user-owned-model discovery and device/live acceptance.
- [#249](https://github.com/arjanvandermeer/health-data-importer/issues/249): release-safeguard evidence and human review hold.
- [#259](https://github.com/arjanvandermeer/health-data-importer/issues/259): CloudKit staging backup exclusion and cleanup.

The earlier numeric-privacy-rule proposal was exploratory, not a verified production setting.
The shared pipeline now preserves source-backed candidates locally. Any further privacy-rule
change must retain exact unit/value evidence and be evaluated through #159; do not restore
heuristic unit repair or treat tokenization as anonymization.
