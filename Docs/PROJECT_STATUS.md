# Project status and documentation baseline

Reviewed 3 October 2026 against merged main `e1d5b01df9c3fd0334e4e49e03d27d49d2f05c73`.
This is a dated snapshot, not a live deployment monitor. Check GitHub and the exact
TestFlight build before declaring a change available to a tester.

## Implemented on main

| Area | Behavior | Important limit |
| --- | --- | --- |
| iOS app | SwiftUI app for iOS 26+, document review, selected-only Apple Health writes, archive and re-analysis | Apple Foundation extraction requires compatible hardware and an available system model |
| macOS CLI | Shared extraction/validation, JSON output, file-based archive | No HealthKit writes; CLI archive is separate from iOS CloudKit |
| Inputs | PDF, HTML, XLSX on iOS and macOS; additional Office formats on macOS | No built-in scanned-PDF OCR; legacy XLS unsupported; no silent document truncation |
| XLSX | Real 30-row fictional workbook, 60 timestamped measurements, cell provenance, Files sample installation | Device/provider acceptance remains on #210 |
| Extraction | Shared source-backed candidate preparation, model metadata/classification, local source/date/unit verification | Tokenization reduces exposure but does not guarantee anonymity |
| Managed hosted models | Gemini 2.5 Flash-Lite, Claude Sonnet 5, GPT-5.4 through the Worker | Exact model IDs must be allowed by both Worker and provider account |
| User-owned models | OpenRouter or custom OpenAI-compatible HTTPS endpoint, endpoint-bound Keychain key, billing consent, fictional connection test, persisted selection | Manual model entry; arbitrary provider protocols and local HTTP Ollama are not certified |
| Storage | Private CloudKit assets and encrypted metadata on iOS; Complete File Protection for local staging/retrieval | End-to-end cloud protection depends on Advanced Data Protection; staging hardening is open in #259 |
| Deletion | Separate original-only, analyzed-values-only, and combined deletion; receipt-based HealthKit cleanup | Physical-device partial-failure/retry acceptance remains on #208 |
| Apple Health backup | Developer-only protected temporary CSV export, partial access handled without prohibited correlation authorization requests | Not a full replacement for Health's native export; see [scope](APPLE_HEALTH_CSV_BACKUP.md) |
| Telemetry | Privacy-restricted Sentry traces, errors and symbols; app-start profiling disabled to restore display tracking | Warm-start acceptance remains open in #170; errors alone are not an installation history |
| TestFlight feedback | Idempotent GitHub issue/comment import; original Apple feedback retained | Screenshot pixels are not redacted automatically |

## Pending work is not shipped behavior

As of this snapshot:

- [PR #232](https://github.com/arjanvandermeer/health-data-importer/pull/232): isolated native UI enforcement and parsed release endpoint validation; open, with checks on an older base.
- [PR #231](https://github.com/arjanvandermeer/health-data-importer/pull/231): readable HealthKit metadata labels; open, physical Details screenshots required.
- [PR #250](https://github.com/arjanvandermeer/health-data-importer/pull/250): consent-based OpenRouter model discovery; open, release hold retained.
- [PR #257](https://github.com/arjanvandermeer/health-data-importer/pull/257): remove model details from the home upload action; open. Main still includes that subtitle.
- [PR #258](https://github.com/arjanvandermeer/health-data-importer/pull/258): expand the managed catalog to eight models and add low-cost availability validation; open. Main still contains three models.
- [#252](https://github.com/arjanvandermeer/health-data-importer/issues/252), [#254](https://github.com/arjanvandermeer/health-data-importer/issues/254), and [#255](https://github.com/arjanvandermeer/health-data-importer/issues/255): Summary hierarchy, model-selection states, and Save Configuration design changes. Figma proposals are not implementation evidence.
- [#168](https://github.com/arjanvandermeer/health-data-importer/issues/168): App Attest design exists, but the production Worker still uses a shared app bearer token.
- [#259](https://github.com/arjanvandermeer/health-data-importer/issues/259): temporary CloudKit staging backup exclusion, error cleanup, and abandoned-file recovery are not yet implemented.

## Release evidence and known gaps

The existing offline gate passes, but that does not mean all release requirements pass.
The [3 October audit](https://github.com/arjanvandermeer/health-data-importer/issues/249)
records the full offline gate and coverage on the baseline above. This documentation
refresh does not replace that audit or clear its human review hold.

- Main's gate builds the iOS app but does not execute its native UI suite. The latest
  recorded complete same-SHA result is 53/56, with three Settings failures; a new
  full run is needed after remediation, not a reduced selection of passing tests.
- [3 October canary](https://github.com/arjanvandermeer/health-data-importer/actions/runs/37111922469)
  failed both OpenRouter sample checks with `provider_authentication_failed` before
  completing the repeated/parity matrix. The account-policy update in #256 does not
  itself prove that the scheduled credential path now works.
- Hosted catalog and workbook suites are opt-in and absent from the scheduled canary.
- Release endpoint validation currently uses string patterns and accepts unsafe or
  malformed variants; PR #232 addresses this.
- Mutation execution is unavailable until a reviewed immutable runner is pinned.
  The 40% target is not a measured current result.
- The current main ruleset requires `PR quality` and resolved threads, but zero
  approving reviews. An independent-approval requirement remains a policy decision.
- Physical CloudKit, HealthKit, Keychain, Apple Foundation and visual acceptance
  cannot be inferred from deterministic tests or a successful simulator build.

See [QUALITY.md](../QUALITY.md) for commands and release obligations. Historical
reviews retain their original evidence and must not be read as current status.

## Documentation maintenance

When behavior changes, update the relevant README section and operational guide in
the same PR. Update this dated snapshot when pending work lands or release evidence
changes. Keep exact model IDs aligned with the code and Worker configuration. Never
replace a failed or unavailable validation result with an assumption of success.
