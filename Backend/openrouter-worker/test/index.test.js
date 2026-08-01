import assert from "node:assert/strict";
import test from "node:test";
import worker from "../src/index.js";

const AUTH_TOKEN = "test-proxy-auth-token-at-least-32-characters";

test("worker preserves client model and request quality parameters", async () => {
  const originalFetch = globalThis.fetch;
  let upstreamRequest;
  globalThis.fetch = async (url, options) => {
    upstreamRequest = { url, options, body: JSON.parse(options.body) };
    return new Response(JSON.stringify({ choices: [] }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  };

  try {
    const response = await worker.fetch(
      new Request("https://worker.test/v1/chat/completions", {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${AUTH_TOKEN}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          model: "openai/test-model",
          messages: [{ role: "user", content: "test" }],
          seed: 42,
          provider: { require_parameters: true },
        }),
      }),
      {
        OPENROUTER_API_KEY: "test-key",
        OPENROUTER_PROXY_AUTH_TOKEN: AUTH_TOKEN,
        OPENROUTER_MODEL: "google/fallback-model",
        ALLOWED_ORIGIN: "https://app.test",
      },
    );

    assert.equal(response.status, 200);
    assert.equal(upstreamRequest.url, "https://openrouter.ai/api/v1/chat/completions");
    assert.equal(upstreamRequest.body.model, "openai/test-model");
    assert.equal(upstreamRequest.body.seed, 42);
    assert.deepEqual(upstreamRequest.body.provider, { require_parameters: true });
    assert.equal(upstreamRequest.options.headers.Authorization, "Bearer test-key");
    assert.equal(response.headers.get("access-control-allow-origin"), "https://app.test");
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("worker uses configured fallback model when the client omits one", async () => {
  const originalFetch = globalThis.fetch;
  let upstreamBody;
  globalThis.fetch = async (_url, options) => {
    upstreamBody = JSON.parse(options.body);
    return new Response(JSON.stringify({ choices: [] }), { status: 200 });
  };

  try {
    const response = await worker.fetch(
      new Request("https://worker.test/v1/chat/completions", {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${AUTH_TOKEN}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ messages: [] }),
      }),
      {
        OPENROUTER_API_KEY: "test-key",
        OPENROUTER_PROXY_AUTH_TOKEN: AUTH_TOKEN,
        OPENROUTER_MODEL: "google/fallback-model",
      },
    );

    assert.equal(response.status, 200);
    assert.equal(upstreamBody.model, "google/fallback-model");
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("worker rejects requests when its OpenRouter secret is missing", async () => {
  const response = await worker.fetch(
    new Request("https://worker.test/v1/chat/completions", {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${AUTH_TOKEN}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ messages: [] }),
    }),
    { OPENROUTER_PROXY_AUTH_TOKEN: AUTH_TOKEN },
  );

  assert.equal(response.status, 500);
  assert.deepEqual(await response.json(), {
    error: "OPENROUTER_API_KEY is not configured.",
  });
});

test("worker rejects chat requests without proxy authentication", async () => {
  const response = await worker.fetch(
    new Request("https://worker.test/v1/chat/completions", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ messages: [] }),
    }),
    {
      OPENROUTER_API_KEY: "test-key",
      OPENROUTER_PROXY_AUTH_TOKEN: AUTH_TOKEN,
    },
  );

  assert.equal(response.status, 401);
  assert.equal(response.headers.get("www-authenticate"), "Bearer");
  assert.deepEqual(await response.json(), { error: "Unauthorized." });
});

test("worker rejects chat requests with the wrong proxy token", async () => {
  const response = await worker.fetch(
    new Request("https://worker.test/v1/chat/completions", {
      method: "POST",
      headers: {
        "Authorization": "Bearer wrong-token",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ messages: [] }),
    }),
    {
      OPENROUTER_API_KEY: "test-key",
      OPENROUTER_PROXY_AUTH_TOKEN: AUTH_TOKEN,
    },
  );

  assert.equal(response.status, 401);
  assert.deepEqual(await response.json(), { error: "Unauthorized." });
});

test("worker fails closed when proxy auth secret is missing or weak", async () => {
  const response = await worker.fetch(
    new Request("https://worker.test/v1/chat/completions", {
      method: "POST",
      headers: {
        "Authorization": "Bearer short",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ messages: [] }),
    }),
    {
      OPENROUTER_API_KEY: "test-key",
      OPENROUTER_PROXY_AUTH_TOKEN: "short",
    },
  );

  assert.equal(response.status, 500);
  assert.deepEqual(await response.json(), {
    error: "OPENROUTER_PROXY_AUTH_TOKEN is not configured securely.",
  });
});

test("health checks do not require proxy authentication", async () => {
  const response = await worker.fetch(
    new Request("https://worker.test/health"),
    {},
  );

  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true });
});
