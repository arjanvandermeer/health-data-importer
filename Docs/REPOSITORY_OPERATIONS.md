# Repository architecture and operations

This document is the operational map for `health-data-importer`. It explains
which component owns each responsibility, where credentials belong, what runs
automatically, and how to recover safely. It contains names and procedures, not
secret values.

## System map

```text
Local CLI ───────────────┐
                        ├─ Swift extraction and validation package
iOS SwiftUI app ─────────┘             │
       │                               ├─ optional OpenRouter model call
       ├─ private CloudKit archive     │        through Cloudflare Worker
       ├─ Apple Health writes          └─ local Apple Foundation model
       ├─ Sentry telemetry
       └─ TestFlight distribution
               │
               ├─ Apple feedback webhook → Cloudflare Worker
               │                              │ verified repository_dispatch
               └─ App Store Connect API ← GitHub Action
                                              ├─ LLM duplicate classification
                                              ├─ GitHub issue + native image
                                              └─ delete copied Apple feedback
```

## Repository ownership map

| Path | Responsibility |
| --- | --- |
| `Sources/HealthDataImporterCore` | Extraction, privacy tokenization, model providers, validation, and source evidence |
| `Sources/HealthDataImporterCLIKit` and `Sources/HealthDataImporter/CLI.swift` | CLI commands and file archive interface |
| `Sources/HealthDataImporterAppSupport` | Reusable iOS state, CloudKit, HealthKit, settings, and presentation logic |
| `iOS/HealthDataImporterIOS` | SwiftUI application, entitlements, Sentry adapter, and bundled assets |
| `Backend/openrouter-worker` | Authenticated OpenRouter proxy and verified Apple webhook relay |
| `Tools/openrouter-pr-review` | Trusted automated pull-request reviewer and issue maintenance |
| `scripts` | Quality gates, governance checks, build support, and TestFlight feedback import |
| `Tests`, `Features`, and `TestCorpus` | Unit/integration tests, behavioral contracts, and versioned extraction fixtures |
| `.github/workflows` | GitHub-hosted quality, review, canary, mutation, and feedback jobs |

## Local development

Required tools:

- macOS with the current Xcode selected by `xcode-select`;
- Swift 6.2 or newer;
- Node.js 22 and npm;
- GitHub CLI 2.99.0 or newer for native issue attachments;
- Wrangler, installed through `Backend/openrouter-worker/package-lock.json`.

Initial setup:

```bash
cp .env.example .env
npm --prefix Backend/openrouter-worker ci
npm --prefix Tools/openrouter-pr-review ci
swift build
./scripts/quality-gate.sh
```

`.env`, `.dev.vars`, App Store Connect `.p8` keys, downloaded feedback, model
responses, and patient documents must never be committed.

## Configuration inventory

### Local CLI and iOS build configuration

The root `.env.example` describes the model-provider settings. A local `.env`
may contain an OpenRouter key for the CLI. The production iOS app must use the
Cloudflare proxy and must not contain an OpenRouter secret. Run
`scripts/generate-ios-app-env.sh` for the generated, ignored iOS environment
file described in the primary README.

### Cloudflare Worker

Non-secret configuration is in `Backend/openrouter-worker/wrangler.jsonc`:

- `OPENROUTER_MODEL` and `ALLOWED_MODELS` select the proxy models;
- `ALLOWED_EXTRACTION_MODELS` separately permits ScaleDown Extract and Cloudflare
  Clairic on `/api/alpha/extractions`; these must not be routed through chat;
- `GITHUB_REPOSITORY` identifies the one repository that can receive feedback
  dispatches;
- Cloudflare rate-limit bindings protect model requests.

Deploy the proxy before releasing an app that selects the extraction models. The
read-only `scripts/check-deployed-models.mjs` check verifies both allowlists on
every version receiving traffic. See [the extraction deployment guide](openrouter-extraction.md).

Store these with `wrangler secret put`; never place values in `wrangler.jsonc`:

| Secret | Purpose |
| --- | --- |
| `OPENROUTER_API_KEY` | Upstream model requests from the app |
| `OPENROUTER_PROXY_AUTH_TOKEN` | Private/test client authentication for the model proxy |
| `APP_STORE_CONNECT_WEBHOOK_SECRET` | HMAC secret shared only with Apple's webhook configuration |
| `GITHUB_DISPATCH_TOKEN` | Fine-grained GitHub token used only to send `repository_dispatch` |

Create `GITHUB_DISPATCH_TOKEN` as a fine-grained token restricted to this
repository and the minimum permission accepted by GitHub's repository-dispatch
endpoint (`Contents: write`). It cannot create issues directly. A separate
credential, available only to the trusted Action, performs the GitHub issue and
attachment write.

Generate the Apple webhook secret with a cryptographically secure random
generator. Use the exact same value when creating the Apple webhook and when
running:

```bash
cd Backend/openrouter-worker
npx wrangler secret put APP_STORE_CONNECT_WEBHOOK_SECRET
npx wrangler secret put GITHUB_DISPATCH_TOKEN
npm run deploy
```

The webhook URL is:

```text
https://<worker-host>/webhooks/app-store-connect
```

The Worker verifies `x-apple-signature` with HMAC-SHA256 over the untouched
request bytes. It accepts only Apple's screenshot/crash-created event names and
passes only feedback kind, opaque feedback ID, and webhook event ID to GitHub.
It never forwards tester comments, email addresses, screenshots, or crash logs.

### GitHub Actions secrets and variables

Add the following repository Actions secrets:

| Secret | Purpose |
| --- | --- |
| `APP_STORE_CONNECT_APP_ID` | Opaque App Store Connect app resource ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect API issuer ID |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect API key ID |
| `APP_STORE_CONNECT_PRIVATE_KEY` | Complete `.p8` private-key contents |
| `TESTFLIGHT_ATTACHMENT_TOKEN` | GitHub OAuth or classic token used by CLI 2.99+ to create issues/comments and upload native media |
| `OPENROUTER_GITHUBPR_APIKEY` | Filtered key used by the live-model canary |
| `OPENROUTER_GITHUBPR_APIKEY_NOFILTERING` | Trusted automation key used by PR review and TestFlight duplicate classification |

The App Store Connect key must be a Team or Individual key with one of Apple's
supported feedback-management roles: Developer, App Manager, or Admin. Use the
least privileged workable role, restrict access to the app where Apple permits,
and rotate the key if it is exposed.

GitHub's initial native-attachment release documents OAuth and classic personal
access tokens, not the workflow's installation `GITHUB_TOKEN`. Until GitHub
documents installation-token support, use a dedicated OAuth/classic token for
`TESTFLIGHT_ATTACHMENT_TOKEN`. It needs write access to this private
repository. Keep its account access as narrow as GitHub permits, set an expiry,
and do not reuse the Worker dispatch token. The workflow installs GitHub CLI
2.99.0 from GitHub's release archive and verifies the archive against its pinned
SHA-256 digest before execution.

Optional repository variables:

| Variable | Default | Purpose |
| --- | --- | --- |
| `OPENROUTER_TESTFLIGHT_ENDPOINT` | OpenRouter chat completions | Alternate compatible endpoint |
| `OPENROUTER_TESTFLIGHT_MODEL` | `google/gemini-3.6-flash` | Duplicate classifier |
| `TESTFLIGHT_DUPLICATE_CONFIDENCE` | `0.85` | Minimum confidence before appending to an existing issue |

The duplicate classifier receives the new written comment, device/OS fields,
and open issue titles with temporary alphabetic keys. It does not receive
screenshots, tester email, crash logs, existing issue bodies, or numeric GitHub
issue identifiers. The alphabetic keys allow the existing filtered OpenRouter
credential to classify a duplicate even when numeric redaction is enabled.
OpenRouter provider privacy and retention settings still need to match the
repository's policy.

## Register the Apple webhook

After deploying the Worker, create a webhook through App Store Connect API
`POST /v1/webhooks`. Use the same App Store Connect JWT process as the feedback
job and a body shaped like:

```json
{
  "data": {
    "type": "webhooks",
    "attributes": {
      "enabled": true,
      "eventTypes": [
        "BETA_FEEDBACK_SCREENSHOT_SUBMISSION_CREATED",
        "BETA_FEEDBACK_CRASH_SUBMISSION_CREATED"
      ],
      "name": "Health Importer GitHub feedback",
      "secret": "<same random webhook secret stored in Cloudflare>",
      "url": "https://<worker-host>/webhooks/app-store-connect"
    },
    "relationships": {
      "app": {
        "data": { "type": "apps", "id": "<APP_STORE_CONNECT_APP_ID>" }
      }
    }
  }
}
```

Use Apple's `Test Your Webhook` endpoint after creation. A successful Worker
delivery returns HTTP 204. Review App Store Connect webhook deliveries if Apple
reports retries or failures.

## TestFlight feedback lifecycle

Tester email metadata is not copied to GitHub. Email addresses in textual
feedback, titles, metadata and crash logs are redacted before publication;
duplicate-classification requests use redacted feedback and candidate titles.
This text-only safeguard does not redact screenshot pixels or erase GitHub edit
history, notifications, exports or previously downloaded copies.

`.github/workflows/testflight-feedback.yml` runs in three ways:

1. immediately after the verified Worker sends `repository_dispatch`;
2. every day at 04:37 Europe/London as a recovery sweep;
3. manually through `workflow_dispatch` for operator recovery.

The daily job deliberately runs away from the start of the hour, when scheduled
Actions are more likely to be delayed. All three paths execute the same script.
The workflow uses an Ubuntu runner and never invokes Swift, Xcode, the repository
quality gate, or the iOS build.

For each feedback submission, the importer:

1. creates a 15-minute ES256 App Store Connect token in memory;
2. checks all GitHub issues for its stable TestFlight ID marker;
3. retrieves the full feedback and, for screenshots, downloads up to five
   HTTPS images with a 10 MB limit per image;
4. asks the configured model whether an open issue title clearly represents
   the same defect;
5. creates a `bug` issue or comments on the high-confidence duplicate using
   GitHub's native `--attach` support;
6. retains the source feedback in App Store Connect for the TestFlight record.

The stable marker makes every later run recognize already-copied feedback and
skip it without creating a second issue. The recovery sweep continues through
the remaining backlog. If image download, model classification, GitHub
attachment, or issue creation fails, the workflow fails and the Apple feedback
remains available for the next sweep. A screenshot feedback record without a
retrievable image is deliberately retained rather than copied incompletely.

## Other GitHub workflows

| Workflow | Trigger and runner | Purpose and cost note |
| --- | --- | --- |
| `ci.yml` | Push to `main`; Ubuntu plus macOS | Full portable and Apple quality gates. The macOS job includes the simulator build and is the expensive path. |
| `openrouter-pr-review.yml` | PR events, two daily recovery schedules, manual; Ubuntu plus conditional macOS | Trusted validation and owner-only automated review. Apple validation is selected from changed paths. |
| `live-model-canary.yml` | Daily and manual; macOS | Repeated live provider regressions. Consumes model calls and macOS minutes. |
| `mutation.yml` | Manual; macOS | Runs the checksum-pinned, smoke-verified runner on five critical files and enforces the unchanged 40% floor per file. |
| `testflight-feedback.yml` | Apple dispatch, daily recovery, manual; Ubuntu | Copies TestFlight feedback. Does not build iOS. |

All third-party Actions must remain pinned to immutable commit SHAs. Keep the
default `GITHUB_TOKEN` read-only at repository level and grant narrower job-level
permissions in each workflow.

## Apple services

### CloudKit

The iOS app uses the signed-in user's private CloudKit database. Before a
TestFlight release, promote the `HealthDocument` production schema described in
the primary README. Neither the feedback automation nor GitHub Actions has
CloudKit access.

### Apple Health

HealthKit access is requested on device and cannot be validated by a Linux
runner. Review the HealthKit entitlements and on-device behavior for releases
that change import acceptance, deletion, or receipt handling.

### Xcode Cloud and TestFlight builds

Xcode Cloud's `Default` workflow watches `main`, archives the iOS app, and runs
`iOS/ci_scripts/ci_post_xcodebuild.sh` to create build-specific testing notes.
That Apple-hosted pipeline is separate from GitHub Actions. A successful GitHub
workflow does not prove that a build was uploaded or assigned to a tester group.

## Sentry

The public ingestion DSN is compiled into the iOS app. Sentry API authentication
tokens are not. The telemetry contract in the primary README excludes document
content, identity, extracted observations, screenshots, and model responses,
and disables Session Replay. Revisit sampling before broad production release.

## Quality and release contract

Before declaring code complete:

```bash
./scripts/quality-gate.sh
```

The gate runs Swift warnings-as-errors, Swift tests and coverage, an iOS
simulator build, JavaScript governance tests, corpus checks, Worker tests and
coverage, PR-reviewer tests, credential scanning, and diff hygiene. Live model
checks remain separate because they require secrets and incur external cost.
Mutation testing is a separate manual workflow, not part of this gate. See the
[runner review](MUTATION_RUNNER_REVIEW.md) and the exact-SHA
[6 November qualification](MUTATION_QUALIFICATION_2026-11-06.md) for its scope,
retained evidence, survivors and timeout limitations. A passing score does not
complete survivor assessment or establish whole-application mutation coverage.

Do not merge a failing required check, reduce thresholds, overwrite approved
fixtures without explaining the behavior change, or pick up an issue labeled
`human action required`.

Responsive-column UI assertions reveal each action before sampling its frame
and the content-column frame from the same accessibility snapshot. The pair
must remain unchanged for at least 300 ms within a five-second observation
window. Missing, empty or non-finite frames reset settling; stable incorrect
geometry still fails the original 2-point width, 1-point midpoint and 44-point
minimum touch-target assertions. Deterministic clock-driven regressions cover
delayed layout without sleeping or retrying failed tests. Retain the historical
370-point button versus 102-point root failure in #291; a later passing run does
not erase it. The complete iOS suite still runs once per quality-gate invocation.

Apple validation has a 60-minute job limit on pull requests and main. For
manual runs, verify that the required `PR quality` status links to the run
on the tested PR commit. A successful reviewer job alone does not establish
approval. The review decision also requires a linked GitHub issue in the PR
description. Use a non-closing reference for partial work on a broader issue.

Own Model configuration scrolls its inline validation error into view on every
failure, including an identical retry after scrolling away. Editing focus is
cleared before revealing the error; safe error copy, destination consent and
verified-before-save requirements are unchanged. The dark accessibility5
regression positions Test Connection near the lower viewport edge and requires
the complete error to become visible on both attempts. The existing three-second
missing-credentials assertion remains intact. Before the second tap, the
test captures the action and error frames in one accessibility snapshot. At
most six setup drags target the interval with the action center on screen and
the old error below it, correcting in either direction after gesture overshoot.
The hosted #341 failure (action center 919.6667, screen bottom 874) is retained;
the earlier local pass does not erase it. A deterministic geometry regression
requires recovery from that off-screen action, including when Form omits the
off-screen error from its snapshot. The original hidden-error assertion still
runs before tapping; missing snapshot data is not a visibility waiver. Product
visibility assertions,
tolerances and whole-suite enforcement remain unchanged; setup positioning is
not a retry of failed validation assertions. This is bounded runtime coverage
for #295, not approval of visual references, VoiceOver ordering, or the separate
product decisions in #270.

The Files picker can finish switching to Browse after the initial discovery
deadline. The workbook test allows a separate bounded wait for On My iPhone
once the Browse tap returns, without tapping Browse a second time.

The workbook Files-picker regression opens the fictional selected workbook via
the production Import Review Quick Look action, verifies worksheet headers in
the native preview, dismisses it, and checks that the review's deselected row
and import count are unchanged.
After the successful preview, the test simulates the same workbook becoming
unreadable for one attempt. It checks the production alert and recovery
instructions, dismisses the alert, and retries the same file using the real
readability check and native preview. Review selection and import count must
survive the failure and retry. The category/debug-independence callback tests still run.
The review closes Quick Look and releases preview access when the app obscures
its content for privacy. The native workbook test backgrounds the app with
Quick Look open, verifies dismissal and balanced synthetic scope callbacks,
then reopens the original without changing the review selection. It also checks
scope release on native dismissal and on the failed readability check. This
covers those simulator paths for #292, not separate root-view disappearance,
archived-file integrity, physical-device or cloud-provider recovery, or approved
visual references.

### Accessibility Coverage Inventory

This inventory supports [#295](https://github.com/arjanvandermeer/health-data-importer/issues/295).
Keep the existing geometry, dark appearance, large-text and Reduce Motion
assertions. XCTest accessibility queries and screenshots are evidence for the
assertions they accompany, not VoiceOver transcripts or image comparisons.

| Requirement | Existing evidence | Still needed |
| --- | --- | --- |
| VoiceOver reading and focus order | The [iOS UI suite](../iOS/HealthDataImporterIOSUITests/HealthDataImporterIOSUITests.swift) finds labelled controls, checks selected states, and checks the large-text filter stack. | Observe the actual VoiceOver traversal and focus restoration around the document context, filters and review actions. A spatial ordering or element identifier is not proof of that traversal. |
| Representative iPhone sizes | [The device selector](../scripts/select-ios-test-device.mjs) chooses one available iPhone template per gate. The suite exercises different text sizes, appearance and motion on that device. | Record results for a narrow supported iPhone width and a standard width, including title/context and actions without clipping. The compact review layout test alone is not a multi-device matrix. |
| Exact clipboard payload | `testProcessingDataSheets` checks Copy availability, the button label and its accessibility confirmation for all four representations. [Policy tests](../Tests/HealthDataImporterAppSupportTests/ProcessingDataCopyPolicyTests.swift) check exact string preservation before writing. | In an isolated simulator using synthetic content, compare what was actually copied against the complete expected representation, including whitespace. Do not inspect or log a user's clipboard. |
| Abandoning review without writes | [View-model tests](../Tests/HealthDataImporterAppSupportTests/ImportViewModelTests.swift) verify that returning home drops pending state, makes no HealthKit or archive calls, and allows a fresh import. The production navigation hook has a [source contract](../Tests/HealthDataImporterTests/WorkflowContractTests.swift). | Exercise the actual back navigation from Import Review with recording stores and a second synthetic import. Assert zero writes and no stale review selection; rejecting a review is a separate action. |

[#291](https://github.com/arjanvandermeer/health-data-importer/issues/291)
owns the settled-frame observation and its retained historical failure.
[#270](https://github.com/arjanvandermeer/health-data-importer/issues/270)
owns the separate maintainer design choice. Neither is reopened or decided by
this inventory.

### Proposed Visual Reference Pilot

**Status: proposal only.** No screenshot has been approved as a baseline and
no comparison or quality threshold is enabled by this policy. Current
screenshots remain diagnostic attachments.

1. Limit the first proposal to two portrait Import Review states built from
   bundled fictional data: standard width with default text and light
   appearance, and narrow width with accessibility5 text and dark appearance.
   Capture settled document context, filters and review actions. Do not expand
   to other screens or include any real document, credential or account data.
2. Record the exact app commit, fixture revision, Xcode and iOS builds,
   simulator model, viewport/scale, appearance, text size, locale, time zone
   and motion settings. Specify the comparison region and rationale for any
   excluded system chrome. Check reproducibility in two clean captures before
   proposing a reference; retain mismatches rather than retrying to green.
3. Before storing or enforcing a reference, a maintainer must explicitly
   approve the named images, their digests, the environment, the comparison
   region and any tolerance in a dedicated PR. Show the captures and relevant
   geometry/accessibility results. Approval of this proposal or a passing test
   run does not approve images, masks or tolerances.
4. Treat an unexpected difference as evidence to inspect. Keep the previous
   reference, candidate and diff; investigate the app or environment first.
   A baseline replacement, mask, tolerance increase or simulator migration
   requires an explained change and separate explicit maintainer approval.
   Never regenerate a reference automatically to clear a failing check.

Image comparisons would supplement, not replace, the existing runtime
assertions or the full gate. The runtime gaps in the inventory stay open
independently of whether the pilot is adopted.

Completed analysis always enters Import Review, even with a legacy saved
review opt-out. The review setting and automatic write path no longer exist.
The prepared and direct workflow regressions require zero HealthKit writes and
archives before acceptance and exactly one of each afterward. The production
workbook UI test reaches review with the legacy opt-out set; the Settings UI
checks that it cannot be enabled again. Existing partial and re-analysis
tests still exercise their consent and persistence requirements.

## Operational troubleshooting

### Apple webhook does not start an Action

1. Inspect the Apple webhook delivery and HTTP status.
2. Confirm the Worker route ends in `/webhooks/app-store-connect`.
3. Confirm the same HMAC secret is stored in Apple and Cloudflare.
4. Confirm `GITHUB_REPOSITORY` identifies this repository.
5. Confirm the fine-grained dispatch token is unexpired and restricted to this
   repository.
6. Run the TestFlight feedback workflow manually; the daily sweep does not
   depend on the webhook.

### Action fails before creating an issue

Check required GitHub secrets, App Store key role, app ID, OpenRouter account
limits, and the GitHub CLI version. The TestFlight source must still exist and
will be retried.

### Issue exists but TestFlight feedback remains

Rerun the workflow. The importer searches for the exact hidden marker and then
deletes the matching source without adding another comment or issue.

### Duplicate classification seems wrong

The model can only append automatically at or above the configured confidence
and only to a returned open issue number. Raise `TESTFLIGHT_DUPLICATE_CONFIDENCE`
to favor creating separate issues. Exact-ID deduplication is deterministic and
is unaffected by the model.

### Secret exposure

Revoke the affected token/key first, replace it in GitHub or Cloudflare, inspect
workflow and Worker logs for unintended values, and redeliver or manually sweep
feedback only after the replacement is active.
