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

Clients must send this token as:

```text
Authorization: Bearer <OPENROUTER_PROXY_AUTH_TOKEN>
```

Optional non-secret settings live in `wrangler.jsonc`:

```jsonc
{
  "vars": {
    "OPENROUTER_MODEL": "google/gemini-2.5-flash-lite"
  }
}
```

`OPENROUTER_MODEL` is a fallback. When the client explicitly sends a model, the
requested model takes precedence so CLI model comparisons behave as expected.

## Run Locally

```bash
npm run dev
```

The SwiftUI app currently points at:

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

After deploy, update the iOS app endpoint constant to:

```text
https://health-data-importer-openrouter.<your-subdomain>.workers.dev/v1/chat/completions
```

This proxy protects the OpenRouter key from being bundled in the app. It is not yet abuse-proof for public distribution; add App Attest, rate limits, or user accounts before publishing broadly.
The bearer token is the first authentication layer for private/test use. Do not
ship it as the only protection in a public app; use Apple App Attest before
public distribution so the Worker can verify requests originate from legitimate
instances of the iOS app.
