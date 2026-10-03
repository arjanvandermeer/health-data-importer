# Repository architecture and operations

This document is the operational map for `health-data-importer`. It explains
which component owns each responsibility, where credentials belong, what runs
automatically, and how to recover safely. It contains names and procedures, not
secret values. For a dated implementation and release snapshot, see
[Project status](PROJECT_STATUS.md).

## System map

```text
Local CLI ───────────────┐
                        ├─ Swift extraction and validation package
iOS SwiftUI app ─────────┘             │
       │                               ├─ optional OpenRouter model call
       ├─ private CloudKit archive     │        through Cloudflare Worker (managed)
       │                               │        or direct user-owned endpoint
       ├─ Apple Health writes          └─ local Apple Foundation model
       ├─ Sentry telemetry
       └─ TestFlight distribution
               │
               ├─ Apple feedback webhook → Cloudflare Worker
               │                              │ verified repository_dispatch
               └─ App Store Connect API ← GitHub Action
                                              ├─ LLM duplicate classification
                                              ├─ GitHub issue + native image
                                              └─ retain Apple feedback; skip copied IDs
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
swift build
./scripts/quality-gate.sh
```

The PR reviewer has no npm dependencies or lockfile; its tests run directly with
Node.js through the gate. Do not run `npm ci` in that directory.

`.env`, `.dev.vars`, App Store Connect `.p8` keys, downloaded feedback, model
responses, and patient documents must never be committed.

## Configuration inventory

### Local CLI and iOS build configuration

The root `.env.example` describes the model-provider settings. A local `.env`
may contain an OpenRouter key for the CLI. Managed iOS hosting uses the
Cloudflare proxy and must not bundle an upstream secret. User-owned model setup
stores the user-provided key in endpoint-bound device Keychain and connects
directly to that endpoint; it never borrows managed credentials. Run
`scripts/generate-ios-app-env.sh` for the generated, ignored iOS environment
file described in the primary README.

### Cloudflare Worker

Non-secret configuration is in `Backend/openrouter-worker/wrangler.jsonc`:

- `OPENROUTER_MODEL` and `ALLOWED_MODELS` select the proxy models;
- `GITHUB_REPOSITORY` identifies the one repository that can receive feedback
  dispatches;
- Cloudflare rate-limit bindings protect model requests.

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
| `mutation.yml` | Manual; macOS | Currently fails explicitly because no trusted pinned mutation runner is available. |
| `testflight-feedback.yml` | Apple dispatch, daily recovery, manual; Ubuntu | Copies TestFlight feedback. Does not build iOS. |

All third-party Actions must remain pinned to immutable commit SHAs. Keep the
default `GITHUB_TOKEN` read-only at repository level and grant narrower job-level
permissions in each workflow.

## Apple services

### CloudKit

The iOS app uses the signed-in user's private CloudKit database. Before a
TestFlight release, promote the `HealthDocument` production schema described in
the primary README. Neither the feedback automation nor GitHub Actions has
CloudKit access. Sensitive fields use `encryptedValues`; originals use encrypted
CKAsset storage. Account-level Advanced Data Protection determines end-to-end
protection. Local staging cleanup/backup hardening remains tracked in
[#259](https://github.com/arjanvandermeer/health-data-importer/issues/259).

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
Mutation testing is currently unavailable and must be reported as unavailable.
The gate does not yet execute the native UI suite; #102 / PR #232 addresses that
gap. A green build is not proof that all UI or live-provider acceptance checks pass.

Do not merge a failing required check, reduce thresholds, overwrite approved
fixtures without explaining the behavior change, or pick up an issue labeled
`human action required`.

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

This is expected: source feedback is deliberately retained in App Store Connect.
A rerun finds the exact hidden marker and skips the already-copied item without
adding another comment or issue. Do not delete feedback as a recovery step.

### Duplicate classification seems wrong

The model can only append automatically at or above the configured confidence
and only to a returned open issue number. Raise `TESTFLIGHT_DUPLICATE_CONFIDENCE`
to favor creating separate issues. Exact-ID deduplication is deterministic and
is unaffected by the model.

### Secret exposure

Revoke the affected token/key first, replace it in GitHub or Cloudflare, inspect
workflow and Worker logs for unintended values, and redeliver or manually sweep
feedback only after the replacement is active.
