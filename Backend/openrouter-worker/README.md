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

## Deploy

```bash
npm run deploy
```

After deploy, update the iOS app endpoint constant to:

```text
https://health-data-importer-openrouter.<your-subdomain>.workers.dev/v1/chat/completions
```

This proxy protects the OpenRouter key from being bundled in the app. It is not yet abuse-proof for public distribution; add App Attest, authentication, rate limits, or user accounts before publishing broadly.
