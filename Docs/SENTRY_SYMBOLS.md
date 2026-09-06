# Sentry Debug Symbols

Successful Xcode Cloud archive actions run `upload_sentry_dsyms.sh` from the
post-build hook. It uploads the archive's `dSYMs` directory and waits for Sentry
processing. Missing configuration, app symbols, download/checksum errors, and
upload failures fail the post-build hook. Build/test actions and failed archives
skip the upload. TestFlight notes remain optional and independent.

## Setup

Configure these Xcode Cloud workflow variables:

- `SENTRY_AUTH_TOKEN`: a secret dedicated to debug-symbol uploads. Use Sentry's
  debug-file upload token setup with minimum upload permissions (`project:releases`
  for a user token) and restrict access to the intended organization/project as
  supported by your token type. Do not reuse the read-only monitoring token.
- `SENTRY_ORG`: the destination organization slug.
- `SENTRY_PROJECT`: the destination iOS project slug, not its display name or DSN.

These are build-time variables only. Never add the auth token to an Info.plist,
app resource, `.env` bundle, or repository file. The endpoint is `https://sentry.io`.
Authentication is passed through the environment and raw CLI output is suppressed.
Source bundles are not uploaded; dSYMs themselves include function names and source
paths. Runtime telemetry is unchanged.

The script downloads Darwin universal Sentry CLI **3.7.0** from the official
GitHub release and verifies its pinned SHA-256 before execution. When upgrading,
review the release, update both version and digest, and run the script tests.
Temporary CLI files are outside the app and removed on exit.

## Validation And Rotation

After provisioning variables, archive a new build. Confirm the log says
`Sentry dSYM upload and processing completed`, then check the project's Debug Files
for the app UUID from `dwarfdump --uuid` on that archive's app dSYM. Trigger a
controlled, non-patient TestFlight event and confirm app frames show function names
and source locations where available. Record build, release, UUID, and event ID
in issue #171 before closing it. Mocked tests do not prove production symbolication.

Build 45's missing UUID requires the **original matching archive's** dSYM;
symbols from a newer build cannot repair a different binary UUID.

Rotate by creating a replacement upload token with the same minimal access,
replacing the Xcode Cloud secret, verifying an archive upload, then revoking the
old token. Check configuration/scopes and service availability on failure; do not
enable `SENTRY_ALLOW_FAILURE` or bypass the required step.

References: [Sentry debug files](https://docs.sentry.io/cli/dif/),
[Apple Xcode Cloud variables](https://developer.apple.com/documentation/xcode/environment-variable-reference).
