# Platform Adapter Coverage

## Scope and Baseline

This inventory supports issue [#294](https://github.com/arjanvandermeer/health-data-importer/issues/294),
starting at main `1870c0629ec5b54a5085c852c2275445da0e4d93`.
It separates deterministic adapter tests from actual SDK/device integration.
It does not reopen accepted #170, #208 or #259 work or claim full issue completion.

| Boundary | Existing evidence | Remaining scope |
| --- | --- | --- |
| Identity validation and unavailable sources | `IdentityValidationTests.swift` covers provider injection, unavailable-source reports, name/date conflicts and missing document dates. | Actual Contacts and HealthKit permission/reader errors were not exercised by those validator tests. |
| macOS Contacts My Card | This follow-up adds synthetic tests against the production reader's injected authorization and contact-fetch operations. | Real permission dialogs, system My Card access and platform callback behavior remain integration checks. |
| iOS Contacts identity | `IOSActiveUserIdentityProvider` intentionally skips My Card lookup; no iOS Contacts access is added. | Do not require a nonexistent iOS My Card API. |
| HealthKit identity | `HealthKitIdentityReaderTests.swift` exercises the production reader with injected availability/type, authorization and component-read operations: unavailable data/type, all incomplete date combinations, errors/cancellation and exact successful dates. Errors use a generic status without SDK details. | Actual HealthKit authorization completion, platform callbacks and device data remain integration checks, not established by these tests. |
| HealthKit import orchestration | `HealthKitImportTests.swift` covers availability/denial, authorization errors, partial-save failure/retry, cancellation, exact payloads and stable references. | The system query and save paths still need direct integration coverage. |
| HealthKit deletion | `ImportedDocumentDeletionTests.swift` covers orchestration and preserving cloud data on failure. `HealthKitDeletionCallbackTests.swift` drives the native adapter's callback-to-async conversion with synthetic results. | Actual `HKHealthStore.deleteObjects` delivery, authorization and persistence are not exercised. |
| HealthKit metadata | `HealthKitSampleMetadataTests.swift` checks shared metadata in native quantity and pressure samples, legacy metadata and identity wiring. | This is not signed-device persistence or SDK save-failure validation. |
| Apple Foundation components | Component, budget and prepared-request tests exercise availability, options, generated content, injected token counts, complete requests, and cancellation before generation and after a late return. | Real SDK session behavior, cancellation of an in-flight SDK operation, and signed-device behavior remain unqualified. |

## Contacts Reader Follow-Up

The production macOS reader accepts optional internal authorization and My Card
fetch functions. With neither supplied, it uses the same `CNContactStore` request
and the same six keys as before. Nothing is exposed as a public setting or API.
The reader still requests authorization before fetching contact data. The iOS
skip and unsupported-platform behavior are unchanged.

The tests construct synthetic contacts in memory, without calling Contacts
authorization or reading a system contact. They cover:

- denied permission and authorization errors without any contact fetch;
- denied authorization, absent My Card, other Contacts errors, foreign-domain
  errors with matching numeric codes and cancellation errors during fetch;
- generic statuses that do not reveal underlying private error descriptions;
- full-name priority, nickname and organization fallbacks, whitespace trimming;
- missing, full, yearless and incomplete birthdays with exact existing statuses;
- the requested key set and authorization-before-fetch ordering.

No extraction, numeric/unit/date/source evidence, fixtures, thresholds or user
behavior is intentionally changed. This pass does not qualify Contacts callback
completion, HealthKit SDK failures or Foundation session cancellation, and #294
must remain open for those requirements.

Validation results and exact candidate SHA are recorded in the linked PR and
issue after running the complete quality gate. No device or live-model result is
implied by this inventory.

## HealthKit Identity Follow-Up

This bounded pass starts at main `c9719719529de2bf101bc86f07cce41a8f464642`.
The internal date-of-birth reader accepts availability, characteristic-type,
store-factory, authorization and date-component operations, following the
Contacts injection pattern. With no overrides it still uses `HKHealthStore`,
requests no sharing permission and reads only the date-of-birth characteristic. The public identity
providers and the intentional iOS Contacts skip are unchanged.

Eight regression functions exercise twenty-two synthetic cases without requesting
real HealthKit authorization or accessing health data. They verify:

- unavailable data does not resolve a type, authorize or read;
- an unavailable type does not authorize or read;
- the default availability operation matches the SDK's read-only capability
  check, with an unavailable synthetic type preventing any permission/data call;
- authorization errors never read components;
- authorization and read failures, including cancellation and foreign-domain
  errors, return no birthday and do not expose private SDK error details;
- all seven incomplete year/month/day combinations remain unavailable without
  inventing missing components;
- exact zero-padded dates, including a leap-day birthday, are returned only after
  one birthday-only authorization, using the same store for the subsequent read.
- the default SDK-operation bridge calls a test-only `HKHealthStore` subclass's
  overridden authorization callback before its overridden component reader;
  neither operation calls through to the system implementation.

Before the error-status fix, the injected SDK failures exposed a synthetic
birthday and file path through `error.localizedDescription`; both error-path
regressions failed. The status now uses a fixed unavailable-source explanation,
matching the Contacts reader's private-error suppression. Availability, date
formatting, fallback behavior and requested permissions are unchanged. This is
the only intended user-visible behavior change; no source traceability, corpus
fixture, privacy protection or coverage/mutation threshold is relaxed.

Mapping an injected cancellation error does not prove cancellation of an actual
SDK request or callback. Real Contacts/HealthKit permission dialogs and callbacks,
system query/save/delete failure mapping and Foundation session orchestration/
cancellation remain open under #294. Accepted #170/#208/#259 device evidence is
not reopened. No signed-device or live-model qualification is claimed.

## Apple Foundation Budget Cancellation

Request preparation checks cancellation before beginning counted, measured or
fallback work and after each asynchronous token count. A counter that returns
normally to a cancelled task cannot start another counting stage or yield a
prepared request. This does not promise to interrupt an SDK operation already
running. Non-cancelled preparation keeps the existing token budget, complete
document, prompt, candidate values, units and source references.

Six offline regression cases cancel the preparation task before any counting,
during each of the three injected counts, and before the measured and fallback
paths. They require `CancellationError` and verify which counting stages ran,
including zero document-prompt counts for pre-cancelled measured work. The
unmodified implementation returned a request in all six cases and continued
counting after earlier cancellation points. No live model, system permission,
device data, threshold or expected fixture is involved.

This covers budget preparation only. #294 remains open for generation-session
orchestration and the system HealthKit query/save/delete boundaries identified
above. The existing Contacts and HealthKit identity evidence is unchanged.

## Deferred Generation Boundary

Apple Foundation and OpenRouter both use the shared prepared request and
exchange types. Those types check cancellation before invoking deferred
generation, before parsing a normally returned response, and before returning
an already-parsed late exchange. An operation already in progress still
depends on the SDK or transport for interruption; this is not an SDK
cancellation guarantee. Provider wiring, generation options, SDK error
mapping and the exact prompt, response and model-facing document retained for
successful calls are unchanged.

Seven deterministic cases cover lazy single invocation with exact synthetic
source evidence, a pre-cancelled request, valid and malformed late responses,
an already-parsed late exchange, unchanged generation error propagation, and a
real OpenRouter prepared request with a recording transport that must not be
called after cancellation. Before the checks, cancelled tasks could start
generation or transport, accept a late exchange, or attempt to parse a late
malformed response. No live provider or device is needed for these tests.
#294 remains open for real SDK/session integration and the system HealthKit
query/save/delete boundaries.

## HealthKit Deletion Callback

The iOS adapter still deletes only the validated sample type matching the
receipt's exact external UUID. It now calls a shared callback bridge that can
be tested on macOS without constructing a store or requesting authorization.
A confirmed deletion returns the exact framework count, including zero for
an already absent object. An unconfirmed deletion with no error throws even
if a positive count was reported. A framework error takes precedence over
the success flag and count. Known authorization, restriction and availability
errors use the same fixed messages; errors outside the mapping pass through
unchanged. The other iOS operations still use the same error mapping.

Twelve synthetic callback cases cover these outcomes, including unknown
HealthKit codes and unrelated domains with the same code. They do not
exercise the system query/save paths, real HealthKit callback delivery,
permissions or persistence. No HealthKit operation or live model is needed.
Keep #294 open for the remaining integration work.
