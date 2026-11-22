import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import worker from "../src/index.js";

const TOKEN = "synthetic-proxy-token-at-least-32-characters";
const URL = "https://worker.test/api/alpha/extractions";

test("extraction catalog routes both exact models without chat parameters or assets", async () => {
  const configuration = JSON.parse(await readFile(new globalThis.URL("../wrangler.jsonc", import.meta.url), "utf8"));
  assert.equal(configuration.vars.ALLOWED_EXTRACTION_MODELS, "scaledown/extract,cloudflare/clairic");
  for (const model of ["scaledown/extract", "cloudflare/clairic"]) {
    let sent;
    const payload = body(model);
    const response = await withFetch(async (url, options) => {
      sent = { url, options };
      return new Response(JSON.stringify({ model, answers: {}, truncated: false }), {
        headers: { "Content-Type": "application/json", "Set-Cookie": "secret" },
      });
    }, () => worker.fetch(request(payload), env(configuration.vars)));
    assert.equal(response.status, 200);
    assert.equal(sent.url, "https://openrouter.ai/api/alpha/extractions");
    assert.equal(sent.options.redirect, "manual");
    assert.equal(sent.options.cache, "no-store");
    assert.equal(sent.options.headers.Authorization, "Bearer synthetic-upstream-key");
    assert.deepEqual(JSON.parse(sent.options.body), payload);
    assert.equal(response.headers.get("cache-control"), "no-store");
    assert.equal(response.headers.get("set-cookie"), null);
    assert.equal((await response.json()).model, model);
  }
});

test("extraction request schema rejects unsupported capabilities before forwarding", async () => {
  const field = { type: "text", instructions: "Exact patient name" };
  const cases = [
    [], null, { ...body(), assets: {} }, { ...body(), messages: [] },
    { ...body(), model: "google/gemini-2.5-flash-lite" }, { ...body(), model: null },
    { ...body(), state: "  " }, { ...body(), state: 12 },
    { ...body(), fields: [] }, { ...body(), fields: {} },
    { ...body(), fields: Object.fromEntries(Array.from({ length: 129 }, (_, i) => [`field_${i}`, field])) },
    { ...body(), fields: { "bad field": field } },
    { ...body(), fields: { name: null } },
    { ...body(), fields: { name: { ...field, type: "number" } } },
    { ...body(), fields: { name: { ...field, unit: "kg" } } },
    { ...body(), fields: { name: { ...field, instructions: 12 } } },
    { ...body(), fields: { name: { ...field, instructions: " " } } },
    { ...body(), fields: { name: { ...field, instructions: "x".repeat(4_001) } } },
    { ...body(), fields: { name: { type: "list", items: "number", instructions: "Exact entries" } } },
    { ...body(), provider: { require_parameters: true, options: { scaledown: { top_n: 1 } } } },
    { ...body("cloudflare/clairic"), provider: null },
    { ...body("cloudflare/clairic"), provider: { require_parameters: true } },
    { ...body("cloudflare/clairic"), provider: { require_parameters: false, options: {} } },
    { ...body("cloudflare/clairic"), provider: { require_parameters: true, options: null } },
    { ...body("cloudflare/clairic"), provider: { require_parameters: true, options: { scaledown: {} } } },
    { ...body("cloudflare/clairic"), provider: { require_parameters: true, options: { cloudflare: null } } },
    { ...body("cloudflare/clairic"), provider: { require_parameters: true, options: { cloudflare: { include_quantiles: true } } } },
    { ...body("cloudflare/clairic"), provider: { require_parameters: true, options: { cloudflare: { return_state_text: false } } } },
  ];
  for (const payload of cases) {
    const response = await withFetch(() => assert.fail("Invalid extraction reached upstream"),
      () => worker.fetch(request(payload), env()));
    assert.equal(response.status, 400, JSON.stringify(payload));
  }
  for (const configured of ["", undefined, "cloudflare/clairic"]) {
    const response = await worker.fetch(request(body()), env({ ALLOWED_EXTRACTION_MODELS: configured }));
    assert.equal(response.status, 400);
  }
});

test("extraction route retains authentication quotas CORS and narrow routing", async () => {
  const denied = await worker.fetch(request(body(), { Authorization: "" }), env());
  assert.equal(denied.status, 401);
  const throttled = await worker.fetch(request(body()), env({ IP_RATE_LIMITER: { async limit() { return { success: false }; } } }));
  assert.equal(throttled.status, 429);
  for (const route of ["/api/alpha/decisions", "/api/alpha/extractions/", "/alpha/extractions", "/v1/responses"]) {
    const response = await worker.fetch(new Request("https://worker.test" + route, { method: "POST" }), env());
    assert.equal(response.status, 404);
  }
  const method = await worker.fetch(new Request(URL), env());
  assert.equal(method.status, 405);
  const origin = await worker.fetch(request(body(), { Origin: "https://unapproved.test" }), env());
  assert.equal(origin.status, 403);
  const preflight = await worker.fetch(new Request(URL, {
    method: "OPTIONS", headers: { Origin: "https://app.test", "Access-Control-Request-Method": "POST" },
  }), env({ ALLOWED_ORIGIN: "https://app.test" }));
  assert.equal(preflight.status, 204);
});

test("extraction redirects and upstream failures never expose source data", async () => {
  for (const status of [302, 401, 429]) {
    const response = await withFetch(async (_url, options) => {
      assert.equal(options.redirect, "manual");
      return new Response("private source or credentials", { status, headers: { Location: "https://unapproved.test" } });
    }, () => worker.fetch(request(body()), env()));
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: "Model provider request failed." });
    assert.equal(response.headers.get("location"), null);
  }
});

function body(model = "scaledown/extract") {
  return {
    model, state: "Patient name TOKEN_AAAA\nWeight TOKEN_AAAB TOKEN_AAAC",
    fields: {
      patient_name: { type: "text", instructions: "Exact patient name with source offsets" },
      category_bodyMeasurement: { type: "list", items: "text", instructions: "Exact measurement labels only" },
    },
    provider: model === "cloudflare/clairic"
      ? { require_parameters: true, options: { cloudflare: { return_state_text: true } } }
      : { require_parameters: true },
  };
}

function request(payload, headers = {}) {
  return new Request(URL, {
    method: "POST", headers: {
      Authorization: `Bearer ${TOKEN}`, "Content-Type": "application/json", "CF-Connecting-IP": "203.0.113.9", ...headers,
    }, body: JSON.stringify(payload),
  });
}

function env(overrides = {}) {
  return {
    OPENROUTER_API_KEY: "synthetic-upstream-key", OPENROUTER_PROXY_AUTH_TOKEN: TOKEN,
    ALLOWED_EXTRACTION_MODELS: "scaledown/extract,cloudflare/clairic",
    CLIENT_RATE_LIMITER: { async limit() { return { success: true }; } },
    IP_RATE_LIMITER: { async limit() { return { success: true }; } }, ...overrides,
  };
}

async function withFetch(replacement, run) {
  const original = globalThis.fetch;
  globalThis.fetch = replacement;
  try { return await run(); } finally { globalThis.fetch = original; }
}
