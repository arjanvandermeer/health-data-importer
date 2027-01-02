# Health Report Importer

Review measurements from your reports and save supported results to Apple Health.

On iPhone, choose a PDF, HTML file or Excel workbook (.xlsx). For example, if a fictional report lists 70 kg on 1 July, compare the weight, unit and date with the original before selecting it. Unreadable pages can leave results out. Check rejected and unsupported rows separately. Only approve the measurements you want to write and grant Apple Health permission for those types.

Apple Vision reads documents on device. Hosted or personal remote models send report content to the selected service. Tokenization can mask some identifiers but cannot guarantee anonymity. Check the model and original-file retention settings before importing. Keeping a report in Uploaded Documents is separate from saving measurements to Apple Health.

### Hosted-service build switch

The iOS target defaults to `ENABLE_HOSTED_MODEL=YES`. Set this Xcode build setting
to `NO` (for example, `xcodebuild ... ENABLE_HOSTED_MODEL=NO`) to build an app with
only on-device and bring-your-own-model choices. This controls the compile-time
`HDI_HOSTED_MODEL` condition; do not override that condition separately.
Disabled builds omit the hosted choice and picker, reject a saved hosted selection
with an actionable error, and replace bundled AppEnv.local with on-device-only
configuration. Shared proxy credentials are not included, even when supplied by
the build environment. User-owned credentials and tokenization options still work.
Use the same setting for Debug and Release when changing the target in Xcode.
The switch does not disable the deployed Worker or revoke credentials in older
builds. While enabled, the existing shared-token risk remains. The App Attest plan
in Docs/PROXY_DEVICE_AUTH_PLAN.md is superseded by this product decision (#168),
not implemented by this flag.

The separate macOS command-line tool reads local PDF, HTML and Office documents and exports measurement JSON. Its file support differs from the iPhone picker.

For the complete map of the Swift targets, iOS and Apple services, Cloudflare
Worker, GitHub workflows, secrets, deployments, and recovery procedures, see
[`Docs/REPOSITORY_OPERATIONS.md`](Docs/REPOSITORY_OPERATIONS.md).

## Run

```bash
swift run health-data-importer path/to/document.pdf
```

The tool associates each measurement with its source date, prints validated JSON, and stores the successfully imported original in iCloud Drive. Measurements from different dates remain separate, including repeated values. A report date may be used when no more specific measurement or specimen date is available; birth dates, invalid dates, and ambiguous dates cannot make a measurement ready for import. Stdout contains only the extraction JSON; archive notices and errors are written to stderr, so redirecting stdout produces a valid JSON file.

Control output and archiving explicitly when needed:

```bash
swift run health-data-importer --no-archive path/to/document.pdf > extraction.json
swift run health-data-importer --archive-dir ./ImportedFiles path/to/document.pdf
swift run health-data-importer --output extraction.json path/to/document.pdf
```

`--no-archive` disables original-file retention. `--archive-dir` stores the original in a specific directory instead of the default iCloud location. `--output` atomically writes JSON to the selected file and leaves stdout empty. `--no-archive` and `--archive-dir` cannot be combined.

Override the model if needed:

```bash
swift run health-data-importer --model openai/gpt-4o-mini path/to/document.pdf
```

It prints the extraction to stdout. It does not write to Apple Health.

### Stored original files

Successful imports retain the original file in the app's iCloud Drive container. Each entry records the original file name, extracted document date (when found), upload date, and a SHA-256 digest of the archived bytes. Direct file lookup verifies the archived file before returning its URL. Retrieval copies into a temporary file, verifies those exact exported bytes, and only then moves the file to its destination; changed or corrupt content is rejected and the temporary copy is removed.

Archiving is best-effort: extraction output is still shown if iCloud is unavailable or storage fails, with a separate warning explaining that the original was not retained. Corrupt or partially synced metadata is reported without hiding valid stored files.

```bash
swift run health-data-importer files list
swift run health-data-importer files retrieve <id> [destination]
swift run health-data-importer files delete <id>
```

The optional destination can be a file path or a directory; when omitted, retrieval uses the current directory. For local development or machines without the app's iCloud container, use `--archive-dir` for a single import or set `HEALTH_DATA_IMPORTER_ARCHIVE_DIR` to change the default archive directory. A single `ImportedFileStore` instance serializes its archive operations. Coordinate access externally when multiple processes or separately constructed store instances target the same archive.

The output includes the LLM extraction, an identity validation report, and a deterministic observation validation report. The observation report says whether each observation is accepted, unsupported, or rejected, which Apple Health key it maps to when one exists, and why.

## Configure Model Provider

The importer has a pluggable model-provider layer. The default provider remains OpenRouter-compatible chat completions using Gemini 2.5 Flash Lite:

Create a local `.env` from `.env.example`:

```bash
cp .env.example .env
```

Then set:

```bash
LLM_PROVIDER=openrouter
OPENROUTER_API_KEY=sk-or-v1-your-key-here
OPENROUTER_MODEL=google/gemini-2.5-flash-lite
```

`LLM_PROVIDER` supports:

- `openrouter`: the existing OpenRouter or Cloudflare Worker path.
- `apple-foundation`: Apple's on-device Foundation Models framework, when the current SDK, OS, and device support it.

`OPENROUTER_MODEL` is an OpenRouter model slug, such as `google/gemini-2.5-flash-lite`, `openai/gpt-4o-mini`, or `anthropic/claude-3.5-sonnet`.

For iOS, do not bundle an OpenRouter key in the app. Use the Cloudflare Worker proxy in `Backend/openrouter-worker` and point the app at that proxy endpoint. The CLI can also use the proxy by setting:

```bash
OPENROUTER_ENDPOINT=http://127.0.0.1:8787/v1/chat/completions
OPENROUTER_PROXY_AUTH_TOKEN=<same value stored in the Worker secret>
```

For non-generative, on-device document extraction (the default for new app settings):

```bash
LLM_PROVIDER=apple-vision
```

Apple Vision's `RecognizeDocumentsRequest` reads PDF pages on iOS/macOS 26 or later,
retaining table cells and page geometry. Header-based code selects measurement
columns; ambiguous tables are left for review, not guessed. Numeric and known-unit
disagreements with selectable PDF text stop processing. No language model or cloud
request is used. Existing saved provider choices are not silently migrated.
See [Apple Vision extraction](Docs/apple-vision-extraction.md) for limits and tests.

The hosted picker also includes ScaleDown Extract and Cloudflare Clairic through
OpenRouter's alpha Extractions API. Deploy the updated proxy route before using
them; see [the OpenRouter deployment changes](Docs/openrouter-extraction.md).

For the existing generative Apple Foundation Models option:

```bash
LLM_PROVIDER=apple-foundation
```

This keeps document extraction, prompt-injection validation, tokenization, detokenization, source-date association, identity checks, and HealthKit validation local. The provider only replaces the model-generation step. Before calling the Apple model, Swift deterministically extracts ordered, source-backed observation candidates and classifies known metrics through the bundled HealthKit catalog and digit-bearing term registry. One FoundationModels guided-generation request extracts document metadata and may classify only unresolved candidate IDs; malformed, duplicate, missing, or invented classifications cannot remove or alter locally extracted values, units, or source text. On iOS 26.4 and later, the provider measures the instructions, guided-generation schema, complete user prompt, response allowance, and safety margin against the model's context size. If the complete request cannot fit, analysis stops and asks for a smaller file. Earlier iOS 26 releases use a conservative whole-request allowance. The prepared request retains its prompt, token map, and complete input, so execution uses exactly the previewed content. Neither provider may drop sections to fit a budget. The result includes non-PII provider diagnostics with the model-call, candidate, model-classified, and deterministic-fallback counts before it reaches the shared validator. If Apple Foundation Models are unavailable, the app fails with a clear provider-unavailable error instead of falling back silently.

### Prompt Overrides

The importer supports provider/model-specific prompt files. Prompt selection order is:

1. `LLM_PROMPT_PATH=/absolute/path/to/prompt.txt`
2. Bundled `Prompts/<provider>-<sanitized-model>.txt`
3. Bundled `Prompts/<provider>.txt`
4. Built-in default prompt

An unreadable or empty `LLM_PROMPT_PATH` stops the command with a configuration error; it never silently falls back. Local prompt files in the current working directory are not loaded. Use `health-data-importer config` to display the selected prompt source and redacted configuration. Every successful `ProcessedImport` also records the exact prompt source used by its model request. Both providers use one built-in prompt and the same source-candidate contract by default. Code retains measurement values, units, and source text; model output classifies unresolved candidate IDs and extracts metadata. Prompt overrides must follow this metadata/classification contract; the output schema is supplied by the adapter. Raw observation responses remain readable for existing recordings and older results, but are subject to the same source verification before import.

`.env` files are ignored by Git.

## iOS App

Open the real iOS app project, not `Package.swift`, when running in the simulator:

```bash
open iOS/HealthDataImporterIOS.xcodeproj
```

Use the `HealthDataImporterIOS` scheme. The Xcode app target depends on the
repository's local `HealthDataImporterCore` package product; it does not mirror
core source files or resources in the project. SwiftPM delivers the metric
catalog and prompts through the core resource bundle, so adding a core file or
package resource requires no Xcode project edit. The app also consumes the
`HealthDataImporterAppSupport` package product, which owns the import state
machine and structured result parsing outside SwiftUI. The app requires iOS 26
and always uses Apple's `SystemLanguageModel.default` on device for Apple
Foundation Models. That provider is the default; Settings can instead
select hosted Gemini extraction through the configured OpenRouter proxy. The app
does not bundle an OpenRouter API key. On-device extraction requires an Apple
Intelligence-capable device with Apple Intelligence enabled and its model ready.
The simulator can exercise the interface, but model extraction may be unavailable.

The app target has a **Generate App Environment** build phase. Debug builds may
load the ignored root `.env` or `AppEnv.local`; process-environment values take
precedence. An Xcode Cloud archive must provide `OPENROUTER_ENDPOINT` and
`OPENROUTER_PROXY_AUTH_TOKEN` as workflow environment variables. The endpoint
must be a valid HTTPS Cloudflare Worker URL ending in `/v1/chat/completions`,
with a valid hostname and port and no username, password, query, or fragment.
Custom proxy domains and explicit HTTPS ports are supported. Direct OpenRouter
hosts are rejected regardless of capitalization, port, path, or trailing dot.
The proxy token must contain at least 32 characters. Release validation uses
Python 3 (available with the Xcode command-line tools), parses locally without
contacting the endpoint, and never includes input values in errors. The archive fails when either value is missing or when the
endpoint points directly at OpenRouter, preventing a release with a broken
hosted-model option. The generated `AppEnv.local` resource contains only
`LLM_PROVIDER`, `OPENROUTER_ENDPOINT`, `OPENROUTER_MODEL`, and
`OPENROUTER_PROXY_AUTH_TOKEN`; it never copies `OPENROUTER_API_KEY`. The static
proxy token remains extractable from a distributed app, as noted in the Worker
security guidance below.

After deploying the Worker, run the opt-in production smoke check with Node.js
22 or later and the local ignored proxy configuration:

```bash
node --env-file=.env scripts/openrouter-proxy-smoke.mjs
```

This checks that an unauthenticated request returns HTTP 401, then sends only
the fixed synthetic text `Reply with exactly OK.` to Gemini 2.5 Flash-Lite through
the configured Worker. It never reads a document or sends an OpenRouter API key,
does not follow redirects, and prints only status codes and a pass/fail result.
The authenticated call incurs a small model charge. The script deliberately
accepts only HTTPS `workers.dev` chat endpoints and times out requests after
60 seconds. Run it manually after deployment, not on every commit. A successful
backend check does not replace verifying the new TestFlight app build.

The import flow is Upload, optional Before Analysis, Processing, optional Import
Review, Documents, and Summary.
Home uses the Record Timeline layout and advances through eight local headlines
once per app launch, with no animation or changes while navigating. Upload Health
Document remains the primary action. When the archive has reports, Home shows
the stored report count and latest import date; View Uploaded Documents opens
the archive. The record section is hidden for an empty archive. Model and
processing details stay off Home. The picker offers PDF, HTML and XLSX,
which can be extracted locally on iOS. OCR and prompt-injection
validation happen locally first. When **Before analysis** is on under Settings >
**Import Workflow**,
Before Analysis then shows the file metadata, selected model and privacy mode,
and (when developer diagnostics are enabled) the exact OCR text and prepared
model input. No model request is made until the user chooses **Analyze Document**.
The screen omits the optional-pause Settings reminder; model disclosures and
required missing-page warnings remain visible.
Hosted-model confirmation, Before Analysis, Processing and Import Review share
the same disclosure naming the selected model and OpenRouter, including the
warning that tokenization does not guarantee anonymity, or that original health information leaves the device when tokenization is off. Review uses the import's
provider configuration even after temporary preparation data is released; later
settings changes cannot relabel a remote extraction as on-device.
Turning **Before analysis** off starts model analysis immediately after local preparation.

Import Review is required after analysis. Settings does not offer a review
opt-out, and a previously saved opt-out has no effect. **Install Sample Files**
and its success/error feedback appear while **Enable developer tools** is on,
independently of **Show processing/debug buttons**. Turning the master switch off
hides sample installation, feedback, export and the debug toggle; it preserves
the saved debug preference. Removing the Settings storage reminder does not change automatic
original-document storage or temporary-data cleanup.

For partially readable documents, Before Analysis prioritizes **Analyze Readable
Pages** when more than 25% of pages are readable. At or below 25%, **Choose Another
Copy** comes first and is emphasized instead. Both choices remain available when
some pages are readable, but analysis always requires an explicit tap. The
missing-page warning and mandatory partial-result review remain in place. A
document with no readable text is blocked before analysis. Processing-limit
omissions never receive the preferred-continue treatment.

Processing reports reading, source-safety checks, model analysis and Apple
Health compatibility validation as separate stages. The filename, active model,
processing destination and tokenization disclosure remain visible before
preparation finishes, including for user-configured providers. Diagnostic
buttons expose only representations that are available at that moment;
model response and untokenized output stay disabled until produced.
PDF, HTML and XLSX are also registered as document types. From Files, Mail, or another
document provider, choose **Open in Health Importer** to launch the existing app
and send the selected file through the same import pipeline. This uses iOS
document opening rather than a Share Extension: Apple does not allow Share
Extensions to launch their containing app.
Before Analysis and Processing provide Cancel while work is active, and failures
provide Try Again. Cancellation clears the in-memory OCR, tokenized input, model
response, and untokenized output; it prevents a late model result from being
displayed or archived. Each active preparation or analysis phase has a five-minute
deadline measured by a cancellation-aware continuous clock. The default timer is
owned by the app-support module; tests can still inject a controlled timer.
PDF, HTML and XLSX
reading runs away from the main UI thread and checks for cancellation while
extracting. A timeout produces a recoverable error and a late model response can
never be archived.

Failed analysis shows the selected document and model, a safe error-specific
message, and full-width **Try Again** and **Cancel** actions. Retry preserves the
attempt’s model and allows only one active attempt; persistent errors do not
retry automatically. With Before Analysis enabled, returning there prepares the
document again because failed-attempt OCR and model input have already been
released. Cancel clears the failed selection without deleting stored documents
or Apple Health data. Pre-import failures explicitly state that nothing was
imported; partial-write failures retain their separate review/recovery flow.
**Technical details** is available only with **Show processing/debug buttons**
enabled. It contains an allowlisted error category/status, never raw provider
responses, credentials, or model output. Processing-data controls retain their
existing availability checks.

Successful analysis pauses at Import Review before any Apple Health write or
document archive, including when no metrics are ready. Every extracted metric appears exactly once as Ready
to import, Rejected with its validator reason, or Not supported by Apple Health.
Accept submits only the ready observations through the Apple Health import
capability. When Apple Health explicitly denies write access before any samples
are written, the app archives the validated document with an empty HealthKit
receipt, exits Import Review, and shows one dismissible reminder that no metrics
were added to Apple Health. Other authorization, write, partial-write, and
archive failures keep the review available for safe retry. Reject discards the
pending review without calling the capability or archiving. The iOS writer
requests access only for the represented HealthKit types, then writes each
accepted quantity or blood-pressure correlation using its validated canonical
value, unit, and effective date. Rejected and unsupported observations never
reach the HealthKit adapter.

Percentage measurements remain in percentage points throughout extraction and
review. The HealthKit request planner converts them once to fractions (13.1% body
fat becomes 0.131; 98% oxygen saturation becomes 0.98). Original values, units,
source evidence, and deterministic identifiers are unchanged. Retries rebuild
from the original reviewed values, not from previously converted quantities.
Deletion uses stored type/UUID receipts and does not reconstruct quantities.
This fix does not automatically alter percentage samples saved by older builds.

Every sample receives a deterministic HealthKit external UUID. Before saving,
the app queries that UUID among samples created by this app, so repeated Accept
actions and retries skip values HealthKit already stored. A partial failure
reports each failed metric and keeps the review available; retry writes only
the missing values. HealthKit metadata contains the original numeric value and
unit plus SHA-256 references for the source document and exact evidence line.
It does not contain filenames, names, raw OCR, prompts, model responses, or the
source line itself. The encrypted archived extraction retains the source text
that can be verified against the evidence hash.

New Apple Health samples use readable metadata labels: **Source Document Reference**,
**Source Evidence Reference**, **Original Value**, **Original Unit**, and
**Observation Index**. The exact values are unchanged across quantity samples,
blood-pressure correlations and their components. Apple's metadata API permits
custom string keys and string/number/date values ([Apple documentation](https://developer.apple.com/documentation/healthkit/hkobject/metadata)).
These custom labels do not use Apple's `HK` prefix or replace Apple-defined keys.
Existing samples keep their legacy `com.arjanvandermeer.health-data-importer.*`
labels. No sample is rewritten or duplicated: retries and deletion use the unchanged
`HKMetadataKeyExternalUUID` and stored type/UUID receipts, not the custom labels.
The app does not read those old custom fields, so no dual-key migration is required.
Actual label appearance in Apple Health Details still requires physical-device validation.

Each Import Review metric shows its own measurement date in both the visible row
and its accessibility label, including rejected and unsupported metrics. Dates
retain their extracted precision; absent dates say "Measurement date unavailable"
instead of falling back to the report date.

Import Review uses a compact navigation title so the document and results begin
directly below the back navigation, without a reserved large-title gap.
Import and Reject actions stay visible below the scrolling review content, even
for long documents. Selectable measurements use a single green checkbox;
already-saved measurements remain non-selectable, and rejected/unsupported
measurements retain their status icons.
Review rows and Summary cards display the measurement name, measurement date,
then value. Date-only evidence is localized without adding a time or shifting
the calendar day. Offset-qualified ISO timestamps are displayed in the user's
locale and time zone. Ambiguous, incomplete, invalid, or missing dates show
`Measurement date unavailable`; no import date is substituted. Original date
strings and source identities are preserved. Source-supported 24-hour times are
bound to the measurement row or its associated date heading, with exact source
offsets. Competing times are not guessed, and model-supplied times are replaced
with source evidence. Times with offsets are converted to the user's time zone;
times without offsets use the device's local time zone. Older archives without
verified times remain date-only. HealthKit requires an instant for date-only
samples, so the existing local-noon storage convention remains, without displaying
that convention as an extracted time.
Every Import Review includes `View Original File` immediately below the document
title, independently of model, debug controls, or completeness warnings. Preview
uses the selected source, not OCR/model text, and does not change measurement
selection. An inaccessible original produces a retryable message without leaving
review. Any granted file security scope is released when preview closes or the
screen disappears; preview does not delete a saved original.
Ready metrics have checkboxes, selected by default. The `Import N Metrics` button
counts only selected rows. With no selected measurements, it becomes
`Import Document Only`: the original is archived and appears in Documents without
requesting or writing Apple Health data. This also works when extraction returns
no measurements or all measurements are rejected/unsupported. Rejecting the import
still discards the pending import instead. Only selected accepted observation
identities reach the HealthKit writer. Rejected, unsupported, and already-saved
rows cannot be selected. The post-parsing header retains only the document title;
destination/privacy disclosures remain before and during analysis.
Changing the Ready, Rejected, or Unsupported filter returns to the document
header. The navigation bar remains opaque while scrolling, including when debug
details keep an empty category scrollable.
It also exposes selectable, scrollable views of the original OCR
text, exact prepared model input, unmodified model response, and locally
untokenized response. These sensitive representations remain in memory for the
pending review only. They are never placed on the clipboard automatically,
archived, logged, added to analytics, or attached to Sentry. They are cleared
after cancellation, rejection, or successful completion.

The Apple provider has a separate on-device context budget. It sends at most
6,000 characters of deterministic evidence-aware document text, prioritizing
identity, dates, measurements, tables, and headings. The generated extraction
is marked as truncated whenever that second-stage budget removes evidence. The
Apple prompt deliberately omits the full HealthKit mapping catalogue because
that mapping is performed and validated by Swift code after extraction.

The iOS target includes Sentry crash reporting through the project's public
client ingestion DSN. Error events, performance traces, and trace-based profiles
are sampled at 100% in both development and production as an initial
observability baseline. Revisit these rates before broad production rollout. Release
health, crash handling, app-hang and watchdog detection, MetricKit, app-start
tracing, time-to-full-display, SwiftUI screen transactions, user actions,
network and file-I/O spans, and failed-request capture are enabled.
App-launch CPU profiling is disabled on Sentry 9.24: its synthetic launch
transaction prevents SwiftUI screen transactions from receiving initial/full
display measurements. Normal trace profiling and app-start timing remain enabled.
The SDK persists launch-profiling settings, so an upgraded installation may need
a second launch before the corrected screen measurements appear. Validate on a
physical device using the Mobile Vitals dashboard, filtering by release and
production environment; simulator checks verify screen measurements locally,
but do not prove production ingestion or device cold/warm-start classification.

Routine launches, successful or cancelled imports, and button activity use
structured logs, metrics, transactions, or breadcrumbs rather than Sentry
Issues. Only failed or timed-out imports create error events. The mobile event
schema uses the stable log messages `mobile.app.launched`,
`mobile.app.lifecycle`, `mobile.ui.action`, and `mobile.health_import`.
Counters are emitted as `mobile.app.launch`, `mobile.app.lifecycle`,
`mobile.ui.action`, and `health.import.event`; distributions are emitted as
`health.import.duration` and `health.import.stage.duration` in milliseconds.
Import transactions also carry `import.duration` and one
`stage.<stage>.duration` measurement per completed processing stage.

Import telemetry is limited to event kind, terminal outcome, elapsed
milliseconds, processing stage, provider, app build, and short commit. It never
includes the selected filename, document text, patient or clinician fields,
observations, model output, screenshots, view hierarchy, or default user PII.
Session Replay is intentionally disabled because the app displays sensitive
health information. The DSN permits event ingestion only; do not add a Sentry
API authentication token or other private credential to the app target.

Xcode Cloud archive builds also require the build-only Sentry dSYM upload
configuration. See [debug-symbol setup and rotation](Docs/SENTRY_SYMBOLS.md).
Missing configuration or a failed upload fails the post-build hook visibly.

The Xcode Cloud `Default` workflow watches `main`. A successful iOS archive is
prepared for internal TestFlight distribution and assigned to the `Internal
Testers` group by its post-action. Manual Organizer uploads do not run that
post-action and must be assigned to a TestFlight group separately. The app
declares that it uses only exempt system encryption, so routine builds do not
require a new export-compliance questionnaire.

For each successful Xcode Cloud archive, `iOS/ci_scripts/ci_post_xcodebuild.sh`
generates `iOS/TestFlight/WhatToTest.en-US.txt`. Xcode Cloud publishes that file
as the build-specific TestFlight “What to Test” text. The default note describes
the triggering commit and links every referenced issue, the merged pull request,
and the exact commit. If a workflow intentionally batches multiple mainline
commits into one build, set the non-secret `TESTFLIGHT_BASE_COMMIT` environment
variable to the previous build's commit; the note then covers the exclusive
range from that commit through `CI_COMMIT`. Failed archives, non-archive actions,
and manual Organizer uploads do not generate these notes.

After a successful accepted Apple Health write, or after an explicit write-access
denial with no HealthKit samples saved, the validated extraction and original
file are archived and the app opens Documents. Each row uses the imported document's
title, report date, and clinician metadata. Summary displays only observations
that have a deterministic Apple Health key and passed validation; rejected and
unsupported values are never presented as importable health data. Removing the
original file keeps the validated summary but permanently removes access to the
source document. The three separately confirmed Manage Data actions preserve
the independent original/analysis deletion behavior described below, including
receipt-backed removal of Apple Health samples created by this import.

Summary groups Health Check, Import Details, Health Values, and Manage Data in
that order. Import Details records the selected model identifier, on-device or
hosted execution, and whether tokenization was enabled for that analysis. This
application-generated provenance is stored within the existing encrypted
extraction result, including after re-analysis; no additional CloudKit field or
schema deployment is required. It never contains API keys or endpoint URLs.
Older records show "Analysis details not recorded" rather than inferring a model
from current settings. Apple does not expose a model version here, so none is
invented. Partial-source warnings and the re-analysis action sit with provenance.
Manage Data uses compact neutral rows and retains all destructive confirmations.

After a successful save, the document list immediately shows the confirmed
archived record before navigating there. The Imported label uses the native
localized date and shortened time, respecting the user's time zone and 12/24-hour
preference; full timestamps remain stored and determine sort order.
Measurement dates and times are unchanged. If no usable report date is
stored, the list uses source-verified measurement dates from saved validation:
one date, or the earliest-to-latest range. Unverified dates are never used. This
also works for existing archives without rewriting them. The list omits the
partial-document badge; review and summary retain completeness warnings.
Overlapping refreshes cannot replace a
newer listing with an older response. While CloudKit's query index catches up,
the store fetches recently saved record IDs directly; it retains no additional
document-content cache. Missing/deleted records are not resurrected, and other
storage failures remain visible as warnings.

The Summary screen offers **Re-analyse document** while the original remains
available. It uses the current settings and model version through the same
preparation, extraction, and validation flow, and always pauses for review.
Previously saved measurements remain visible as **Already saved**, without
selection controls. New validated measurements can be selected for Apple Health;
Save Analysis alone updates the archived analysis without additional health writes.
The existing document ID, original file, import timestamp, and previous HealthKit
receipt history are retained. Cancelling review leaves the archive unchanged.
Temporary retrieved copies are removed when the workflow is discarded or completed.
Legacy receipts are used only when their complete write history can be established;
otherwise re-analysis fails safely instead of risking duplicate writes. Saved-value
matching includes verified measurement times when available, preserving distinct
same-day measurements. Existing date-only receipts conservatively block the same
type/value/unit/day even when a later analysis discovers a time, to avoid duplicating
previously saved samples. Old samples are not silently rewritten.
No new CloudKit field or production schema deployment is required.

On iOS, successful imports are stored in the signed-in user's private CloudKit
database, not in the app developer's account and not as visible files in iCloud
Drive. The original document is a CloudKit asset. Its safe original filename is
retained in an encrypted CloudKit field so the app can identify and restore the
document for its owner; it is never taken from model output. Legacy records that
do not contain a trustworthy filename use `Health document.<ext>` without
renaming or discarding their archived asset. Extracted JSON, document date,
upload date, document type, and content digest also use CloudKit encrypted
fields. After accepted values are written to Apple Health, encrypted
`healthKitReceiptJSON` stores their HealthKit type identifiers, app-generated
external UUIDs, and saved-measurement history used by re-analysis. This lets the
app remove exactly the samples created by a document and show previously saved
measurements when re-analysing it. Summary offers three separately confirmed actions:

- **Delete Original Document** removes only the asset; analysis and Apple Health samples remain.
- **Delete Analyzed Values** deletes the recorded Apple Health samples first, then clears analysis and receipt history while retaining the original, filename, fingerprint, and document record.
- **Delete Document and Values** deletes the recorded Apple Health samples first, then the complete document record.

HealthKit failure keeps the analysis and receipt available for retry. If CloudKit
fails after HealthKit deletion, retry safely treats already-absent samples as
deleted. Analysis-only deletion checks the archive snapshot before clearing it;
if another device changed the analysis or receipt, reopen the document to refresh
before retrying. The cleared analysis uses an empty JSON object and an empty
receipt in the existing encrypted fields, so no new production schema is needed.
Cancelling a confirmation performs no deletion. Local staging and retrieved
preview copies use complete iOS Data Protection and are removed when they are
no longer needed. The app never falls back to a public or shared CloudKit
database. Advanced Data Protection, when enabled by the user for their Apple
Account, provides Apple's strongest iCloud protection; the app cannot enable
that account setting itself.

CloudKit upload staging is explicitly excluded from device backup before copying
document bytes. Directory and file protection/exclusion failures stop the upload;
partial copies are cleaned up without replacing the original error. Staging
leases remain active through CloudKit completion, including duplicate checks,
errors and cancellation. Store instances in the app share a synchronized lease
registry so recovery cannot remove an active upload.

On each new staging operation, cleanup retries up to 100 previously failed
removals and examines at most 200 direct entries for abandoned UUID-named regular
files older than 24 hours. Recent files, active leases, unrelated names, nested
directories and symlink targets are not removed. This bounds recovery work after
an interrupted process; additional passes may be needed for a large backlog.
Cleanup failures emit only a fixed diagnostic, never filenames, document content
or paths. Originals and cloud/HealthKit records are untouched. Ordinary file
deletion is not a guarantee of secure erasure, and a failed deletion may retain
protected temporary bytes until recovery succeeds. This registry covers the app
process; a future extension sharing this staging directory would require a
cross-process lease mechanism before adoption.

Before extraction, the app computes the selected file's byte length and
SHA-256 digest locally from a protected staging copy. It compares both values
with encrypted metadata in the user's private CloudKit database and rejects an
exact duplicate before invoking a model or presenting an import review. The
filename and fingerprint are never sent to a model or stored in queryable
CloudKit fields. Legacy records without a byte length use their encrypted
SHA-256 digest as the compatibility check.

The iOS CloudKit production environment must contain a `HealthDocument` record
type with one Asset field named `documentAsset` and the encrypted fields
`fileName`, `documentType`, `documentDate`, `uploadedAt`, `contentLength`,
`contentSHA256`, `extractionJSON`, `originalRemovedAt`, and
`healthKitReceiptJSON`. Promote that schema to production before distributing
a TestFlight build that uses this storage path.

PDF, HTML and XLSX extraction are available in the app. Other Office document extraction remains macOS-only because the CLI uses helper tools such as `textutil` and `unzip`.

## Cloudflare Worker Proxy

The native JavaScript Worker lives in `Backend/openrouter-worker`.

### User-owned model credentials (foundation only)

Issue #178 is being implemented in stages. `OwnModelConfiguration` validates a
complete HTTPS chat-completions URL and model identifier; URL credentials,
queries, and fragments are rejected. `OwnModelCredentialStore` keeps user keys
in a separate, non-synchronizing Keychain service with
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Keys are bound to the full
endpoint, including its path and non-default port. Changing the endpoint does
not transfer a key; changing only the model at that same endpoint can reuse it.
Removing one endpoint's key leaves other endpoint credentials untouched.

This foundation does not yet add a Settings option, make network requests, or
change managed Cloudflare/OpenRouter authentication. Endpoint syntax validation
is not a connectivity, provider-capability, or local-network security check.
The setup UI, fictional-data connection test, explicit destination/billing
consent and shared extraction integration must be completed
before enabling user-owned models. No provider key belongs in UserDefaults,
diagnostics, document archives, or bundled configuration.

The shared hosted transport uses a fresh ephemeral URL session per request,
with URL caching, cookies and URL credential storage disabled. It refuses all
HTTP redirects, including same-host redirects: authorization and document data
apply only to the originally configured endpoint. Configure the final endpoint
directly; a redirect is reported as an HTTP failure, never followed or retried
at another destination. Sessions are invalidated after success or failure.
This does not change the selected model, endpoint or explicit bearer credentials,
and does not enable the unfinished user-owned-model UI.

### Versioned hosted models

Settings offers **Gemini 2.5 Flash-Lite** (`google/gemini-2.5-flash-lite`),
**Gemini 3.8 Flash** (`google/gemini-3.8-flash`), **Claude Sonnet 5**
(`anthropic/claude-sonnet-5`), **Claude Sonnet 5.5**
(`anthropic/claude-sonnet-5.5`), **GPT-5.4** (`openai/gpt-5.4`), **GPT-6 Luna**
(`openai/gpt-6-luna`), **GPT-6.1 Sol** (`openai/gpt-6.1-sol`), and **o3 Mini**
(`openai/o3-mini`).
Apple Foundation Models remains the default, on-device option. The
MODEL settings group shows the versioned picker and shared privacy warning only
after hosted processing is selected and confirmed; switching back to Apple hides
both without forgetting the saved hosted model. Cancelling confirmation keeps
on-device processing selected. The existing
persisted `gemini` choice still selects Gemini 2.5 Flash-Lite. An unknown or
retired saved choice remains unavailable until the user chooses another model;
it is never silently replaced. Explicit version names are not immutable provider
weights: providers can still update or retire an endpoint.

Gemini is the economy candidate for simple reports, Claude the candidate for
narrative-heavy reports, and GPT the candidate for complex multi-date reports.
These are evaluation hypotheses, not proven clinical-quality rankings. All use
the same extraction schema, tokenizer, prompt-override resolution, and local
source-traceability checks. Sampling parameters are model-specific: Gemini uses
temperature/top-p/seed, GPT uses seed, and Claude and o3 Mini omit all three. No
model fallback list is sent. A provider outage or guardrail rejection remains an error. Narrative
lists (medications, conditions, allergies, immunizations, procedures, appointments)
use source-quoted strings, matching the on-device representation; untyped array
items are not accepted by every provider's strict-schema implementation.
Reusable nullable definitions keep the same null/string types within Claude's
schema-compilation limit. All catalog models use the shared extraction contract:
local code extracts measurement candidates with their exact values, units, and
source occurrences; the model returns metadata and classifications for unresolved
candidates. Measurement dates are bound to their original source context locally.
Legacy model-supplied quotes are not extended to repair missing unit evidence.
Source verification rejects measurements whose value, unit, or date cannot be
verified together. Unknown units remain nullable; required corpus units and
invented values or units still fail the regression checks.

The iOS selection overrides `OPENROUTER_MODEL` and requires an authenticated HTTPS
proxy. It never uses a direct OpenRouter API key. Deploy the Worker allowlist and
confirm the production OpenRouter key allows each exact ID before releasing these
choices. Provider-neutral consent and authenticated app proxy configuration are
included; the upstream OpenRouter API key stays on the Worker.

The low-cost live availability check first verifies that the configured IDs are
visible to the OpenRouter key, then sends one tiny fictional strict-schema request
per model with a hard limit of 128 completion tokens and no retries. Across the
eight configured models, that caps generated output at 1,024 tokens. It is opt-in
and never runs in normal CI:

```sh
OPENROUTER_API_KEY=... node scripts/check-openrouter-models.mjs
```

To verify catalog visibility without sending any paid inference request:

```sh
OPENROUTER_API_KEY=... node scripts/check-openrouter-models.mjs --catalog-only
```

An optional paid test compares every catalog model against the same synthetic
report corpus. It reports added/missed/changed observations, metadata/date drift,
source-evidence failures, and latency; cost is explicitly unavailable because the
extraction API does not retain billing metadata. It does not run in normal CI:

```sh
LIVE_HOSTED_CATALOG_TESTS=1 swift test --filter liveHostedCatalogRegression
```

The fictional 30-row XLSX workbook has a separate opt-in repeated catalog check:

```sh
LIVE_HOSTED_WORKBOOK_TESTS=1 LIVE_HOSTED_CATALOG_RUNS=2 swift test --filter liveHostedWorkbookCatalogRegression
```

This predeclares sixteen trials across the eight shipped hosted models, retaining
every failure and latency without retries or replacement trials. It exercises
the shared workbook reader, extraction and source-validation pipeline and
requires all 60 exact value/unit/date/time associations, accepted decisions and
unique source occurrences, independent of output ordering. It never accesses
identity stores or writes Apple Health. Normal CI does not run paid trials;
deterministic tests verify that the evaluator rejects omissions and altered
associations. Cost is reported as unavailable, not estimated. Passing this
fixture does not establish production reliability.
Credential presence is checked before requests. In an isolated worktree, set
`LIVE_MODEL_CONFIG_SOURCE` to a local file path in the checkout containing your
ignored `.env` (for example, its `Package.swift`); the test uses the existing
environment loader without copying credentials. Authentication failures remain
failures and must not be replaced with successful reruns in the same report.

To run the remaining live release checks in GitHub Actions, dispatch **Live
model canary** with `suite=full-matrix`, `providers=openrouter`, and `runs=5`.
This opt-in mode uses the same repository credential as the standard canary.
It runs the multiple-date regression five times, then 80 synthetic report trials
(two documents × eight models × five repetitions) and 40 fictional workbook
trials. Each suite runs once; a failed suite does not prevent the other suites
from running, and any failure fails the job. Logs and exit statuses are retained
as an artifact for 14 days, including failed runs. The scheduled canary remains
unchanged. Apple Foundation requires a separate run on compatible hardware.

For repeated reliability evaluation, set `LIVE_HOSTED_CATALOG_RUNS=3` before
starting (default 1, strict range 1 through 10). The harness prints the complete
model/document/trial plan before requests, executes every planned trial once,
and retains all failures even when a later trial succeeds. Every result includes
latency; the final summary counts passed and failed trials, and any failed trial
fails the test. Invalid counts fail before requests. This is a paid synthetic-only
evaluation, not an automatic retry mechanism; actual provider cost is unavailable.

Configure the endpoint and credentials through the local environment as usual.
For local diagnosis of this synthetic-only suite, set
`LIVE_HOSTED_CATALOG_DIAGNOSTICS=1` to print model inputs and extracted responses.
Do not use personal health records for this regression test or disable production
guardrails to make it pass.

```bash
cd Backend/openrouter-worker
npm install
npx wrangler secret put OPENROUTER_API_KEY
openssl rand -base64 48
npx wrangler secret put OPENROUTER_PROXY_AUTH_TOKEN
npm run dev
```

Deploy with:

```bash
npm run deploy
```

The Worker injects `OPENROUTER_API_KEY` server-side and forwards authenticated OpenRouter-compatible chat completion requests. Clients must send `Authorization: Bearer <OPENROUTER_PROXY_AUTH_TOKEN>`. It enforces byte-bounded JSON parsing, a request schema and model allowlist, strict opt-in browser CORS, Cloudflare per-client/IP rate limits, JSON-only successful upstream responses, a narrow response-header allowlist, safe upstream errors, and `Cache-Control: no-store`. Its `npm test` command enforces 100% line, 100% function, and 95% branch coverage for production Worker JavaScript. This prevents shipping the OpenRouter key in the iOS app and blocks unauthenticated callers, but a static app token is still extractable from a public app. Before public distribution, replace or augment it with Apple App Attest or user-level authentication.

## Supported inputs

The importer reads PDF, HTML, XLSX, DOC, DOCX, RTF, ODT, and PPTX. PDFs are supported when the PDF has selectable text; scanned PDFs need OCR before import.

XLSX imports use a pinned ZIPFoundation reader on iOS and macOS, with a 16 MiB compressed limit, 8 MiB per-entry limit, 32 MiB total expanded limit and 1,000-entry limit. ZIP64, multipart, encrypted, corrupt, duplicate-path and unsafe-path archives are rejected. Workbook relationships determine sheet order; sheet names, row numbers and cell coordinates remain in extracted text. Explicit heading units are repeated beside their corresponding values. Neither formulas nor external references are evaluated; export formula cells as values first. Legacy `.xls` is not supported.

Excel 1900 and 1904 date systems are supported for explicit date styles, with the fictitious 1900 leap day rejected. Date-only cells never acquire a time; date/time cells retain second precision. A `Timestamp (UTC)` heading explicitly supplies UTC for Excel serial dates; otherwise the existing local-time interpretation applies. ISO date cells and text remain source-visible; ambiguous text dates are not guessed. Unsupported formats, merged cells, invalid references, booleans, error cells and precision-losing conversions are rejected before model calls.

`Samples/dummy_health_measurements.xlsx` contains exactly 30 fictional rows with timestamps every 12 hours from 2026-07-01 08:00 UTC, weight `70 + rowIndex/10` kg and glucose `4.5 + (rowIndex % 10)/10` mmol/L (zero-based index). All 60 values are tested through source-date validation. Cell coordinates are rendered as separate column and row components, such as `[column B; row 12]`, so `B12` cannot be mistaken for a vitamin measurement. Converted dates also retain the original Excel serial and date system in the extracted text. Existing archive retrieval and deletion remain unchanged.

The preparation limit is 90,000 extracted characters; provider context limits can be smaller. The local evidence scanner records exact retained and omitted source spans and pages. If any non-whitespace source content would be omitted, analysis stops before a model call and asks for smaller files. Removing whitespace alone is harmless normalization. Automatic section-by-section processing is not implemented.

PDF extraction records which pages have readable text. A page with no extractable text is reported as potentially scanned or blank rather than silently skipped. If no text is readable, import stops with guidance to choose selectable text or apply text recognition. Otherwise, missing pages require an explicit “Analyze N Readable Pages” choice, even when Before Analysis is disabled. Partial results always require review, with the coverage warning retained and an “Import N Metrics” action counting the selected Ready rows. Coverage metadata and warnings remain in saved output, Documents, and Summary; they are separate from individual rejected/unsupported measurements. The CLI fails on partial input because it has no interactive consent flow.

All app paths prepare before execution. Complete documents pause only when Before Analysis is enabled; missing-page consent cannot be disabled. Changing provider, credentials, endpoint, model, or prompt-path settings rebuilds a paused preparation. The model request and token mapping are immutable after preparation. Deadline and cancellation handling is shared, and late completions cannot overwrite a newer import.

The shared pipeline also rejects empty or whitespace-only source text before date inference, input validation or model-request preparation, independently of the document reader. This safeguard does not yet provide a document-only recovery screen or remove the Before Analysis gate; those workflow changes remain tracked in issue #283.

Sample PDF, HTML and XLSX inputs live in `Samples/`. The iOS target includes that directory as
a folder resource rather than listing individual files. Add or remove a supported sample in
`Samples/` and the next app build picks it up without a Swift or Xcode project
edit. In the app, enable **Home → Settings → Developer Tools → Enable developer tools**,
then choose **Install Sample Files**. The processing/debug toggle is independent. The app copies every bundled PDF, HTML (`.html`/`.htm`) and XLSX byte-for-byte to the
on-device **Health Importer Samples** folder, replaces the folder safely when
run again, applies complete file protection, and excludes the copies from
backup. The folder is available in Files under **On My iPhone → Health Importer**.
The expected-result JSON fixtures, legacy XLS files, hidden files, directories
and symbolic links are not copied. The installed samples include
`dummy_health_measurements.xlsx`, the 30-row fictional workbook used for XLSX
import validation. Installation does not analyze documents or write Apple Health.

The opt-in native `testWorkbookCanBeSelectedFromFilesAndReviewed` UI test installs
the bundled samples, selects the workbook through the real Files picker, and
runs production local preparation before showing deterministic review data.
It checks timestamp presentation and deselection without calling a model or
writing Apple Health/iCloud. The model/validation output is fixed in this UI
test; separate physical-workbook pipeline regressions verify all 60 extracted
values and timestamps. Physical-device provider validation remains separate.

## Tokenization and privacy

The internal user-owned-model configuration bridge reads only the API key bound
to the selected endpoint in the device Keychain. It never falls back to managed
proxy credentials, environment keys or another server. Explicit direct-key
requests require HTTPS, refuse proxy-required configurations, and omit
OpenRouter-specific routing preferences when targeting another server. The
shared extraction schema, source validation and redirect protections remain in
place. In iOS Settings, select **Configure Model**, then its configuration button for an OpenRouter
preset or a custom OpenAI-compatible HTTPS chat-completions endpoint. Enter an
API key and a model identifier, confirm the destination and billing,
and pass **Test Connection** before saving. Saving activates this selection;
choosing Apple or managed hosting explicitly restores that provider. The hosted
picker appears only with Hosted selected. Configure Model reveals setup controls
without changing the active provider until setup succeeds. An active custom
configuration replaces that choice with **Your Model** and **Manage Model**;
it is not a fourth option. **Remove Configuration** removes its selected Keychain key.
For the OpenRouter preset, **Find Models** offers discovery after a separate
confirmation to send the draft key to OpenRouter's `/api/v1/models/user` endpoint.
This account-filtered catalog respects provider preferences/privacy/guardrails;
the app lists entries advertising text input/output and structured outputs, plus
the two explicitly supported text-input extraction models (ScaleDown Extract and
Cloudflare Clairic), which use their separate typed-fields API instead of chat.
Names and exact model identifiers appear together. Discovery sends no documents,
does not activate a model, and does not replace the fictional connection test.
Responses are limited to 4 MiB/10,000 entries and a 30-second resource timeout,
with redirects, cookies, cache and shared credentials disabled. Draft changes or
dismissal invalidate pending results. Manual entry remains available for custom
servers, empty catalogs and discovery failures. See the [OpenRouter catalog API](https://openrouter.ai/docs/api/api-reference/models/list-models-filtered-by-user-provider-preferences-privacy-settings-and-guardrails).
Arbitrary custom servers are not certified compatible; physical-device and live
user-owned acceptance remain outstanding in #178.

The internal `OwnModelConnectionTester` tests a user-owned configuration against
two fixed fictional measurements using shared tokenization, extraction, date
and source verification. HTTP success alone is insufficient: both expected
measurements must validate. It neither reads user documents/identity stores nor
archives data or writes Apple Health, performs no retries or fallback, and
returns privacy-safe failures. Success demonstrates this small probe only, not
general extraction quality or compatibility. Settings obtains explicit consent
before this fictional provider request and its possible cost.

The draft-only `OwnModelSetupController` binds destination/billing consent and a
successful connection test to the current endpoint, model and entered key.
Consent must confirm the exact disclosure request shown to the user; stale
dialogs cannot authorize a changed draft. Changing any field invalidates both; changing the endpoint also clears the
draft key. Edits and cancellation invalidate late responses, and testing does
not persist credentials. Save writes the current verified key to its endpoint's
Keychain entry, returns non-secret configuration, and clears the draft key.
Dismissal clears only draft state, never existing saved credentials. The Settings
screen exposes testing, validation failures and save availability from this state.

Provider capability descriptions distinguish explicit user-owned connections
from managed OpenRouter/proxy routing. Direct connections identify the user's
provider account and destination host/port without including URL credentials,
paths, query parameters or fragments. Both tokenization states remain explicit;
managed and on-device descriptions are unchanged. Settings, before-analysis and
processing disclosures distinguish direct traffic from the managed proxy.

The import view model can represent an unavailable configuration without
substituting Apple or managed credentials. It preserves a setup failure message,
blocks selection/import/re-analysis before document access, and invalidates a
prepared analysis if its configuration becomes unavailable. Applying a resolved
configuration restores selection. Import entry points resolve the selection
before file access and analysis. Retries preserve the failed model/input choices,
but refresh matching credentials and honor revoked/unavailable keys.
The home upload action remains label-only even for an invalid saved selection.
Tapping it shows the model-unavailable setup guidance instead of opening the
document picker; the missing home subtitle is not a fallback to another model.

`OwnModelSelectionStore` provides persistence/resolution for that integration.
Saving requires the setup controller's verified draft; only endpoint,
model and selection state enter local preferences. Each resolution reads the
endpoint-bound key from Keychain again. Missing, locked or corrupt configuration
returns a setup failure, never Apple or managed credentials. Explicitly disabling
the selection restores the existing model choice without deleting its key.
Removing it deletes the selected endpoint's key first; a failed deletion remains
retryable. Existing archived results and HealthKit validation are unaffected.

Settings includes **Model Data Privacy > Tokenize model data**, enabled by default for new and existing installations. It applies to both Apple Foundation Models and hosted models and persists when switching models. Turning it off requires confirmation: original document text, filenames, and health values then reach the selected model without token replacement. Apple processing remains on-device; hosted processing sends these originals off-device. Settings and import screens show an off-state warning. Preview, execution, and debug views share the same prepared request and tokenization choice; changing configuration invalidates an already prepared import. Transport authentication, source validation, original-document archival, and temporary-data cleanup are unchanged. The CLI remains tokenized by default.

With tokenization enabled, before passing extracted text to a model provider, the importer tokenizes common sensitive values locally and keeps the token map in memory only. The original filename is retained only as private archive metadata. A separate model-facing copy is replaced first with a neutral display name such as `Health document.pdf`; neither OpenRouter nor Apple Foundation Models receives the original basename. The neutral filename and document text are then scanned together for reserved-token collisions before any token is allocated or any provider is called. The following token-specific protections apply when the setting is enabled:

- The privacy-safe display filename is replaced with `TOKEN_FILENAME`. Detokenization restores only that neutral name, never the original filename.
- Email addresses are replaced with `TOKEN_EMAIL_ADDRESS`, then `TOKEN_EMAIL_ADDRESS_AAAA`, and so on.
- URLs are replaced with `TOKEN_URL`, then `TOKEN_URL_AAAA`, and so on.
- Detected personal names, numeric values (including Unicode decimal digits and superscript digits), phone-number components, and common English number words are replaced with alphabetic tokens such as `TOKEN_AAAA`, `TOKEN_AAAB`, and `TOKEN_AAAC`.
- Letter-and-digit terms are tokenized as one unit. Known clinical terms use semantic, digit-free tokens defined in `digit-bearing-clinical-terms.json` (for example, `HbA1c` becomes `TOKEN_HEMOGLOBIN_A_ONE_C`); unknown terms use opaque alphabetic tokens. Both forms are restored exactly after extraction.

Tokenization also produces an in-memory audit report. Each entry records the redaction kind (filename, email, URL, phone, numeric value, number word, name, or identifier), generated token, and source location/length. Audit entries deliberately do not retain the source value; reversible values remain only in the separate in-memory token map. Address is a reserved audit kind for future detection, but addresses are not currently redacted.

The model is instructed to copy tokens exactly into its JSON response. After the model returns JSON, the CLI parses the response, detokenizes string values locally, and then runs identity and HealthKit validation. If tokenization would exceed `TOKEN_ZZZZ`, the CLI stops before sending anything to OpenRouter.

The importer also stops before sending if the neutral display filename or extracted document text already contains reserved token-looking text such as `TOKEN_FILENAME`, `TOKEN_EMAIL_ADDRESS`, `TOKEN_URL`, or `TOKEN_AAAA`, because that could collide with generated tokens during detokenization. Failed collision or token-limit checks clear partial token and audit state.

Tokenization is limited and does not guarantee privacy. It does not broadly rewrite prose, addresses, organization names, locations, rare identifiers, unusual spellings, or context that could identify a person. Treat it as a best-effort reduction step, not as anonymization.

As a second line of defense for remote OpenRouter traffic, configure OpenRouter privacy or data rules to redact any remaining numeric value. Known letter-and-digit terms and units such as `HbA1c`, `SpO2`, and `m2` are tokenized before upload. For example, `(?<![A-Za-z_])\d+(?:[.,]\d+)?(?![A-Za-z_])` avoids the app's alphabetic tokens and skips ASCII digits attached to unit letters. The local tokenizer handles known superscript digits, but unusual Unicode forms and unsupported prose may still get through; neither layer is a complete privacy boundary.

## Prompt-injection guardrail

Before tokenization or any model-provider call, the CLI scans the full normalized extracted document text for prompt-injection patterns using `PromptInjectionValidator`, including source text that evidence-aware compression would omit from the model payload. The reusable validator is based on OpenRouter's regex guardrail guidance and detects common instruction overrides, prompt extraction attempts, role spoofing, control tokens, safety bypass requests, and simple evasion forms such as typoglycemia, Base64/hex encoding, and character-spaced text.

Each finding records a stable rule ID, high severity, and exact evidence coordinates in the original source text, including findings detected after character normalization or Base64/hex decoding. The production pipeline uses the default blocking policy; callers that need an interactive review flow can select warn or record-and-continue and receive the structured outcome with the processed import. Non-blocking findings are shown as warnings by both the CLI and iOS presentation layer. Blocked-document messages stay provider-neutral so they are accurate for both remote and on-device models.

This is intentionally conservative. Regex-based detection is not exhaustive, and false positives are possible, so blocked documents should be reviewed before relaxing or allowlisting any pattern.

## Apple Health scope

The extraction prompt asks for:

- Patient details: name, age, date of birth, sex, and identifiers.
- Clinician and organization details: doctor name, role, specialty, facility, address, and phone when present.
- Encounter metadata: visit/report/specimen date, encounter type, and reason.
- Apple Health categories: vitals, body measurements, activity, workouts, sleep, mindfulness, labs, nutrition, symptoms, and clinical context.

Swift binds each measurement to a date in its original source row or preceding date heading. A specimen or measurement date takes precedence over a report date. Every accepted measurement records the original date text and source offsets. Missing, invalid, competing, or ambiguous dates prevent that measurement from being imported; the model cannot supply a replacement. Repeated source occurrences remain separate and retain stable identities for retries. The document summary date remains metadata and never overwrites individual measurement dates.

## Validation

HealthKit mapping rules live in `Sources/HealthDataImporter/Resources/healthkit-metrics.json`. That file contains aliases, HealthKit quantity identifiers, supported units, conversion factors, and plausible min/max ranges.

The LLM does not decide the HealthKit key. Swift code validates the LLM output against this mapping file before printing the final report.

## Tests

Run the normal offline test suite with:

```bash
swift test
```

Run the complete local quality gate with:

```bash
./scripts/quality-gate.sh
```

The gate includes coverage thresholds, Worker tests, credential scanning, diff
hygiene, warnings-as-errors, and the complete iOS simulator UI suite with retained test results. See
[`QUALITY.md`](QUALITY.md) for metrics, CI, mutation testing, live-model canaries,
and release procedures.

The versioned, non-personal offline quality corpus lives in
[`TestCorpus/`](TestCorpus/README.md). It covers every bundled HealthKit metric
and reports acceptance precision/recall, false acceptance/rejection,
unsupported classification, and exact source traceability during the normal
Swift test run. Corpus expectation changes require a written explanation and
changelog entry.

## Automated pull request review

The repository includes a GitHub-native reviewer that runs the quality gate and
uses a configurable OpenRouter endpoint to review every new PR head. It does not
require a locally running Codex agent and it never merges or edits PR branches.
The reviewer requires evidence for linked acceptance criteria and prior findings;
provider, check, or evidence failures produce a neutral `REVIEW_BLOCKED` comment
instead of a false approval, rejection, or failed review job.
Visual or device-only judgments and three consecutive automated change requests
move linked issues to `human action required`, preventing coding agents and the
stale-issue sweep from picking them up until a maintainer acts.
GitHub's ordinary OpenRouter jobs use the filtered
`OPENROUTER_GITHUBPR_APIKEY` Actions secret. The automated review and TestFlight
duplicate-classification model calls use the dedicated `OPENROUTER_GITHUBPR_APIKEY_NOFILTERING` secret; neither name
changes the platform-local `OPENROUTER_API_KEY` used by the CLI or Cloudflare
Worker.
See [`Docs/OPENROUTER_PR_REVIEW.md`](Docs/OPENROUTER_PR_REVIEW.md) for repository
settings, secrets, model routing, trust boundaries, and privacy limitations.

The provider parity corpus under `TestCorpus/provider-parity/` runs offline in
the normal quality gate using governed OpenRouter and Apple Foundation
recordings over the same sample documents. Its report names metadata drift and
observations that were added, missed, changed, rejected, unsupported, or no
longer exactly source-traceable.

Live parity is opt-in and can run either provider or both over that same sample
set. It does not call a model unless explicitly enabled:

```bash
LIVE_MODEL_REGRESSION_TESTS=1 \
LIVE_MODEL_PROVIDERS=openrouter,apple-foundation \
LIVE_MODEL_RUNS=1 \
swift test --filter liveModelProviderParityRegression
```

Direct OpenRouter runs require `OPENROUTER_API_KEY`; a configured Worker proxy
can supply the upstream credential instead. Apple Foundation runs require a
supported Apple Silicon device, operating system, and available system model.
Explicitly selected providers fail when unavailable rather than becoming a
successful skip. The legacy `LIVE_OPENROUTER_REGRESSION_TESTS=1` switch still
runs the full OpenRouter sample expectations.

Live regression request failures use fixed diagnostic categories such as
`incomplete_json`, `output_token_limit`, `provider_authentication_failed`,
`proxy_authentication_failed`, and `network_timeout`. HTTP failures retain only
a valid numeric status. Failure diagnostics omit response previews, provider
bodies, parser context, arbitrary error descriptions, URLs, and underlying
errors. A categorized failure still fails the test; it is not retried or ignored.
The parity report itself includes source values from the governed synthetic
corpus, so these live tests must not be repurposed for personal documents.

## Identity validation

The production import pipeline verifies each observation against the original
document before it can be marked ready. The cited text must exist in the source,
and the metric, numeric value, and supplied unit must form the same measurement;
finding unrelated values elsewhere in the document is insufficient. Failed
verification produces a rejected observation and cannot create a HealthKit write.
Verified results retain the original value/unit and source character position
separately from canonical HealthKit conversions. Provider responses remain
available separately for diagnostics.

The tool checks whether the extracted patient appears to match the active user before any future HealthKit write step.

- Name is compared against Contacts My Card when permission is granted. On macOS only, the local account full name is also used as a fallback signal.
- iOS never uses the device or local account name. iOS does not expose Contacts My Card lookup, so the current iOS provider reports name verification as unavailable unless another identity provider is supplied.
- Name matching allows common nicknames, initials, and small variants using `Sources/HealthDataImporterCore/Resources/name-aliases.json`.
- Date of birth is compared against HealthKit date of birth when HealthKit is available and authorization succeeds.
- Identity lookup is injected through `ActiveUserIdentityProviding`; validation itself can run without Contacts, HealthKit, or local-account access.

This is read-only. The tool still does not write to Apple Health.
