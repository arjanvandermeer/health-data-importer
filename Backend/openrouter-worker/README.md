# OpenRouter Worker Proxy

Native JavaScript Cloudflare Worker that keeps the OpenRouter API key out of the iOS app.

## Configure

Install dependencies:

```bash
npm install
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
    "ALLOWED_MODELS": "google/gemini-2.5-flash-lite,google/gemini-3.8-flash,anthropic/claude-sonnet-5,anthropic/claude-sonnet-5.5,openai/gpt-5.4,openai/gpt-6-luna,openai/gpt-6.1-sol,openai/o3-mini",
    "ALLOWED_EXTRACTION_MODELS": "scaledown/extract,cloudflare/clairic"
  }
}
```

`OPENROUTER_MODEL` is the fallback. Every fallback or client-selected model must
also appear in the comma-separated `ALLOWED_MODELS` list. Add models deliberately
rather than permitting arbitrary OpenRouter routing. Chat requests use
`POST /v1/chat/completions`. ScaleDown Extract and Cloudflare Clairic instead
require `POST /api/alpha/extractions` and the separate
`ALLOWED_EXTRACTION_MODELS` list; there is no chat fallback. Both routes require
the same authentication, browser-origin policy and rate-limit bindings.
The extraction route accepts text state with text/list fields, not raw assets.
See [the extraction integration guide](../../Docs/openrouter-extraction.md).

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

The local Worker development server listens at:

```text
http://127.0.0.1:8787/v1/chat/completions
```

Production app builds must use the configured authenticated HTTPS proxy endpoint,
not this local HTTP address.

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

### Verify the active model catalog

Updating the app catalog or repository configuration does not update a running
Worker. After every model-catalog change or Worker deployment, run this read-only
check from the repository root, with `CLOUDFLARE_ACCOUNT_ID` and
`CLOUDFLARE_API_TOKEN` supplied securely through the environment:

```bash
node scripts/check-deployed-models.mjs
```

Use a token with Workers Scripts Read access. The check compares the exact
`ALLOWED_MODELS` and `ALLOWED_EXTRACTION_MODELS` sets from `wrangler.jsonc` against **every version receiving
traffic**, then confirms the deployment did not change while being inspected.
Missing models, extra models, invalid evidence and API failures all fail the
check. It never writes configuration or calls a model, and does not print
credentials or raw API error bodies. Ordinary quality tests use fixtures; they
do not establish that production is synchronized.

For an allowlist-only repair, retain the active version and configuration for
rollback. Use Cloudflare's settings update to change only `ALLOWED_MODELS`,
preserving all other bindings (including secrets), script settings and code.
Do not replace production code with a local checkout just to change a binding.
Read back the active version and verify its code hash, runtime and unrelated
bindings/settings are unchanged. Rerun the catalog check, then use fixed
synthetic requests through the managed proxy to validate the affected models
and rejection of an unlisted model. A successful direct OpenRouter probe does
not validate the proxy. Record separately which live inference probes passed;
catalog synchronization alone is not proof of inference quality.

After deploy, update the iOS app endpoint constant to:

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
