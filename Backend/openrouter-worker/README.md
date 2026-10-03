# OpenRouter Worker Proxy

Native JavaScript Cloudflare Worker that keeps the managed OpenRouter API key out of the iOS app. User-owned model connections bypass this Worker and use their own endpoint-bound Keychain credentials.

## Configure

Install dependencies:

```bash
npm ci
```

Store the OpenRouter key as a Cloudflare secret:

```bash
npx wrangler secret put OPENROUTER_API_KEY
```

Generate and store a separate proxy authentication token:

```bash
openssl rand -base64 48
npx wrangler secret put OPENROUTER_PROXY_AUTH_TOKEN
```

The same Worker also provides the HMAC-authenticated App Store Connect webhook
relay used by the TestFlight feedback workflow. Its additional secrets are:

```bash
npx wrangler secret put APP_STORE_CONNECT_WEBHOOK_SECRET
npx wrangler secret put GITHUB_DISPATCH_TOKEN
```

`GITHUB_DISPATCH_TOKEN` must be a fine-grained token restricted to this
repository and able to create `repository_dispatch` events. The webhook URL is
`https://<worker-host>/webhooks/app-store-connect`. Complete registration,
permissions, GitHub secrets, failure semantics, and recovery instructions are in
[`Docs/REPOSITORY_OPERATIONS.md`](../../Docs/REPOSITORY_OPERATIONS.md).

Clients must send this token as:

```text
Authorization: Bearer <OPENROUTER_PROXY_AUTH_TOKEN>
```

Optional non-secret settings live in `wrangler.jsonc`:

```jsonc
{
  "vars": {
    "OPENROUTER_MODEL": "google/gemini-2.5-flash-lite",
    "ALLOWED_MODELS": "google/gemini-2.5-flash-lite"
  }
}
```

`OPENROUTER_MODEL` is the fallback. Every fallback or client-selected model must
also appear in the comma-separated `ALLOWED_MODELS` list. Add models deliberately
rather than permitting arbitrary OpenRouter routing.

Browser access is disabled by default. To allow one web origin, set an exact
`ALLOWED_ORIGIN`, such as `https://health-importer.example`. Wildcards are rejected.
Native iOS and macOS requests do not send `Origin` and receive no CORS headers.

The checked-in Wrangler configuration defines two Cloudflare rate-limit bindings:

- `CLIENT_RATE_LIMITER`: 20 requests per 60 seconds for an optional `X-Client-ID`.
- `IP_RATE_LIMITER`: 100 requests per 60 seconds using Cloudflare's connecting IP.

`X-Client-ID`, when supplied, must be an opaque 8-128 character identifier using
letters, digits, `.`, `_`, `:`, or `-`. Do not put a patient name, email address,
or other personal data in this header. Cloudflare rate-limit counters are local to
a Cloudflare location and eventually consistent, so they are an abuse control,
not an exact billing or accounting mechanism.

## Run Locally

```bash
npm run dev
```

Run the Worker tests and enforced production-source coverage thresholds with:

```bash
npm test
```

The test command covers `src/**/*.js` and requires 100% line coverage, 100%
function coverage, and 95% branch coverage. Test and tool files are not counted
toward those production thresholds.

For local CLI/Worker development, the endpoint is:

```text
http://127.0.0.1:8787/v1/chat/completions
```

For local Worker development, put secrets in `Backend/openrouter-worker/.dev.vars`;
that file is ignored by Git:

```bash
OPENROUTER_API_KEY=...
OPENROUTER_PROXY_AUTH_TOKEN=...
```

## Deploy

```bash
npm run deploy
```

After deployment, set `OPENROUTER_ENDPOINT` in the Xcode Cloud workflow
(and local debug configuration) to the deployed URL. Also supply the matching
`OPENROUTER_PROXY_AUTH_TOKEN`; the app build generates `AppEnv.local`. There is
no endpoint constant to edit. Example:

```text
https://health-data-importer-openrouter.<your-subdomain>.workers.dev/v1/chat/completions
```

This proxy protects the OpenRouter key from being bundled in the app. The Worker
enforces request size, schema, model allowlist, CORS, and per-client/IP
rate limits. It accepts successful upstream responses only when they declare JSON,
preserves their status and a narrow allowlist of request/rate-limit headers, and
strips upstream cookies, cache policy, server details, and CORS headers. Upstream
failures are normalized and every response is marked `no-store`.
The bearer token remains only the first authentication layer for private/test use.
Do not ship it as the sole protection in a public app; use Apple App Attest before
public distribution so the Worker can verify legitimate iOS app instances.
