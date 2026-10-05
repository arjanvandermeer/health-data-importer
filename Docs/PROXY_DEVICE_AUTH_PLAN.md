# Proxy device authentication: proposed implementation for #168

Superseded by maintainer decision on 5 October 2026: offer on-device and
bring-your-own-model operation, with the shared hosted option controlled by the
iOS `ENABLE_HOSTED_MODEL` build setting (currently YES). NO compiles out its
selection UI, blocks stale hosted selections and excludes shared credentials from
the generated app environment. This plan is retained as historical design only;
it is not an implementation requirement for closing the revised #168. The shared
token risk remains in enabled and previously distributed builds. Disabling a new
build does not revoke old tokens or shut down the Worker.

Status: design only; not implemented or deployed. The app still uses the existing
shared proxy bearer token. This document does not claim that the remaining public
distribution authentication risk is fixed.

## Mechanism and boundary

Use Apple App Attest for the iOS proxy path. Keep the existing bounded-body reader,
request/schema/model validation, upstream response filtering and safe errors.
Introduce authentication before forwarding and supply its verified key identity
to the existing client quota. Ignore caller-supplied X-Client-ID for quota identity.

The server issues a cryptographically random 32-byte challenge valid for 60 seconds.
Store only its hash, purpose, expiry and key ID in strongly consistent storage.
Registration verifies the attestation certificate chain, certificate validity,
nonce, app/team identity, production environment, credential ID and initial
counter before storing the public key. Development attestations belong to a
separate staging deployment with separate storage and upstream budget.

Each model request carries an App Attest assertion over a versioned canonical
payload containing the challenge, HTTPS origin, method, path and SHA-256 of the
exact bounded request body. Atomically consume the challenge and advance the
stored assertion counter only after verification; concurrent/replayed requests
must not forward twice. The assertion is a one-request credential expiring with
the challenge, so a second bearer-token issuance layer is unnecessary. A revoked
key is rejected at registration and assertion verification. Storage/verifier
failure returns a safe unavailable response and never forwards upstream.

Use IP quotas on challenge/registration routes as well as model requests. Add a
transactional daily aggregate admission counter before upstream forwarding,
including retries and failed upstream attempts. Combine that cap with the existing
body/model/output limits and an upstream account spending cap. The request cap
alone is not an exact currency-denominated budget. Require an explicit deployment
limit; missing quota storage/configuration fails closed.

## CLI and unsupported clients

Keep CLI/development work on the existing direct OpenRouter route with a separate
operator-owned API key and budget. Do not ship that key in iOS or provide a static
secret fallback on the production App Attest endpoint. Unsupported devices should
receive a clear hosted-analysis unavailable state and may choose on-device
analysis when available. Do not silently send their data through another route.

## Migration and rollback

Implement against a versioned staging endpoint first. Validate a signed build on
a supported physical device, then release an app using the new endpoint before
retiring the old endpoint. Keep the migration window explicit and the legacy
endpoint private with a separate, capped upstream key. Public distribution remains
blocked until the shared-secret endpoint is retired. Rollback disables hosted
analysis or returns a safe unavailable response; it must not re-enable static
credentials on the new endpoint. No deployment is part of this design change.

## Required validation and current blocker

Add regressions for wrong app/environment/chain/nonce, malformed or oversized
attestation, altered body/path/origin, expired and reused challenges, counter
rollback/concurrency, revocation, spoofed client IDs, all quota exhaustion paths,
and storage/verifier failure. Exercise the actual verifier and Cloudflare runtime,
not only mocked authentication. Preserve Worker coverage thresholds.

On 2026-09-05, `xcrun devicectl list devices` returned only simulated devices. No
signed-device App Attest registration/assertion was performed. A simulator does
not validate this production boundary. Before implementation is declared complete,
provide a signed physical-device build and staging App Attest/Worker configuration,
then record registration, successful request, replay rejection, revocation and
failure behavior. Issue #168 remains open; this branch does not fix authentication.

The node-app-attest implementation was inspected as a possible verifier but has
not been adopted. Certificate lifetime checks and Cloudflare runtime compatibility
need explicit review and integration evidence before choosing a dependency.

References: [Apple server verification](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server),
[Apple client integration](https://developer.apple.com/documentation/DeviceCheck/establishing-your-app-s-integrity),
[Cloudflare transactional storage](https://developers.cloudflare.com/durable-objects/api/sqlite-storage-api/).
