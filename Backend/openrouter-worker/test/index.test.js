import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import worker from "../src/index.js";

const AUTH_TOKEN = "test-proxy-auth-token-at-least-32-characters";
const CHAT_URL = "https://worker.test/v1/chat/completions";
const CLIENT_IP = "203.0.113.7";

test("Worker lockfile keeps sharp at a patched stable release", async () => {
  const [manifest, lockfile] = await Promise.all([
    readJSON("../package.json"),
    readJSON("../package-lock.json"),
  ]);
  const sharp = lockfile.packages["node_modules/sharp"];

  assert.equal(manifest.overrides?.sharp, "0.35.2");
  assert.ok(sharp, "sharp must remain locked for the Worker toolchain");
  assert.ok(
    compareStableVersions(sharp.version, "0.35.0") >= 0,
    `sharp ${sharp.version} must be at least the patched 0.35.0 release`,
  );
});

test("Worker lockfile keeps undici at a patched stable release", async () => {
  const [manifest, lockfile] = await Promise.all([
    readJSON("../package.json"),
    readJSON("../package-lock.json"),
  ]);
  const undici = lockfile.packages["node_modules/undici"];

  assert.equal(manifest.overrides?.undici, "7.29.0");
  assert.ok(undici, "undici must remain locked for the Worker toolchain");
  assert.ok(
    compareStableVersions(undici.version, "7.29.0") >= 0,
    `undici ${undici.version} must be at least the patched 7.29.0 release`,
  );
});

test("validated requests preserve approved OpenRouter parameters", async () => {
  let upstream;
  const response = await withFetch(async (url, options) => {
    upstream = { url, options, body: JSON.parse(options.body) };
    return upstreamJSON({ choices: [] });
  }, () => worker.fetch(chatRequest({
    ...validBody(),
    temperature: 0,
    top_p: 1,
    seed: 42,
    max_tokens: 12_000,
    provider: { require_parameters: true },
    response_format: strictResponseFormat(),
  }), baseEnv()));

  assert.equal(response.status, 200);
  assert.equal(upstream.url, "https://openrouter.ai/api/v1/chat/completions");
  assert.equal(upstream.body.model, "openai/test-model");
  assert.equal(upstream.body.seed, 42);
  assert.equal(upstream.options.cache, "no-store");
  assert.equal(response.headers.get("cache-control"), "no-store");
  assert.equal(response.headers.get("access-control-allow-origin"), null);
});

test("an omitted model uses the configured allowed fallback", async () => {
  let upstreamBody;
  const response = await withFetch(async (_url, options) => {
    upstreamBody = JSON.parse(options.body);
    return upstreamJSON({ choices: [] });
  }, () => worker.fetch(chatRequest({
    messages: [{ role: "user", content: "test" }],
  }), baseEnv()));

  assert.equal(response.status, 200);
  assert.equal(upstreamBody.model, "google/fallback-model");
});

test("authentication and server configuration fail closed", async (context) => {
  const cases = [
    {
      name: "missing authorization",
      request: () => chatRequest(validBody(), { Authorization: "" }),
      env: baseEnv(),
      status: 401,
      error: "Unauthorized.",
    },
    {
      name: "wrong authorization",
      request: () => chatRequest(validBody(), { Authorization: "Bearer wrong" }),
      env: baseEnv(),
      status: 401,
      error: "Unauthorized.",
    },
    {
      name: "weak proxy secret",
      request: () => chatRequest(validBody(), { Authorization: "Bearer short" }),
      env: baseEnv({ OPENROUTER_PROXY_AUTH_TOKEN: "short" }),
      status: 500,
      error: "OPENROUTER_PROXY_AUTH_TOKEN is not configured securely.",
    },
    {
      name: "missing upstream secret",
      request: () => chatRequest(validBody()),
      env: baseEnv({ OPENROUTER_API_KEY: "" }),
      status: 500,
      error: "OPENROUTER_API_KEY is not configured.",
    },
    {
      name: "missing quota binding",
      request: () => chatRequest(validBody()),
      env: baseEnv({ CLIENT_RATE_LIMITER: null }),
      status: 500,
      error: "CLIENT_RATE_LIMITER is not configured.",
    },
  ];

  for (const item of cases) {
    await context.test(item.name, async () => {
      const response = await worker.fetch(item.request(), item.env);
      assert.equal(response.status, item.status);
      assert.deepEqual(await response.json(), { error: item.error });
      assert.equal(response.headers.get("cache-control"), "no-store");
    });
  }
});

test("request bodies are bounded and parsed defensively", async (context) => {
  const cases = [
    {
      name: "malformed JSON",
      request: () => chatRequest("{not-json", {}, true),
      status: 400,
      error: "Request body contains malformed JSON.",
    },
    {
      name: "declared oversized body",
      request: () => chatRequest("{}", { "Content-Length": "1500001" }, true),
      status: 413,
      error: "Request body is too large.",
    },
    {
      name: "non-decimal content length",
      request: () => chatRequest("{}", { "Content-Length": "1e3" }, true),
      status: 400,
      error: "Content-Length is invalid.",
    },
    {
      name: "streamed oversized body",
      request: () => chatRequest("x".repeat(1_500_001), {}, true),
      status: 413,
      error: "Request body is too large.",
    },
    {
      name: "wrong content type",
      request: () => chatRequest("plain", { "Content-Type": "text/plain" }, true),
      status: 415,
      error: "Content-Type must be application/json.",
    },
  ];

  for (const item of cases) {
    await context.test(item.name, async () => {
      const response = await worker.fetch(item.request(), baseEnv());
      assert.equal(response.status, item.status);
      assert.deepEqual(await response.json(), { error: item.error });
    });
  }
});

test("request schema and model allowlist reject unsupported input", async (context) => {
  const cases = [
    ["disallowed model", validBody("anthropic/not-allowed"), "Model is not allowed."],
    ["null model", { ...validBody(), model: null }, "Model is invalid."],
    ["unknown field", { ...validBody(), plugins: [] }, "Unsupported request field: plugins."],
    ["message role", { ...validBody(), messages: [{ role: "assistant", content: "test" }] }, "Message role must be system or user."],
    ["provider option", { ...validBody(), provider: { require_parameters: false } }, "provider.require_parameters must be true."],
  ];

  for (const [name, body, expectedError] of cases) {
    await context.test(name, async () => {
      const response = await worker.fetch(chatRequest(body), baseEnv());
      assert.equal(response.status, 400);
      assert.deepEqual(await response.json(), { error: expectedError });
    });
  }
});

test("IP and optional client quotas use separate stable keys", async (context) => {
  await context.test("IP quota rejection", async () => {
    const keys = [];
    const response = await worker.fetch(chatRequest(validBody()), baseEnv({
      IP_RATE_LIMITER: limiter(false, keys),
    }));
    assert.equal(response.status, 429);
    assert.equal(response.headers.get("retry-after"), "60");
    assert.deepEqual(await response.json(), { error: "Request quota exceeded." });
    assert.deepEqual(keys, [`ip:${CLIENT_IP}`]);
  });

  await context.test("client and IP keys", async () => {
    const clientKeys = [];
    const ipKeys = [];
    const response = await withFetch(
      async () => upstreamJSON({ choices: [] }),
      () => worker.fetch(chatRequest(validBody(), { "X-Client-ID": "device-session-1234" }), baseEnv({
        CLIENT_RATE_LIMITER: limiter(true, clientKeys),
        IP_RATE_LIMITER: limiter(true, ipKeys),
      })),
    );
    assert.equal(response.status, 200);
    assert.deepEqual(clientKeys, ["client:device-session-1234"]);
    assert.deepEqual(ipKeys, [`ip:${CLIENT_IP}`]);
  });
});

test("upstream failures are normalized without forwarding private details", async (context) => {
  await context.test("upstream HTTP failure", async () => {
    const response = await withFetch(
      async () => upstreamJSON({ error: "private upstream detail" }, 429),
      () => worker.fetch(chatRequest(validBody()), baseEnv()),
    );
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: "Model provider request failed." });
  });

  await context.test("upstream transport failure", async () => {
    const response = await withFetch(
      async () => { throw new Error("private transport detail"); },
      () => worker.fetch(chatRequest(validBody()), baseEnv()),
    );
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: "Model provider request failed." });
  });
});

test("browser CORS is exact while native requests receive no CORS grant", async (context) => {
  await context.test("allowed origin", async () => {
    const response = await withFetch(
      async () => upstreamJSON({ choices: [] }),
      () => worker.fetch(chatRequest(validBody(), { Origin: "https://app.test" }), baseEnv({
        ALLOWED_ORIGIN: "https://app.test",
      })),
    );
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("access-control-allow-origin"), "https://app.test");
  });

  for (const [name, configuredOrigin] of [["wrong origin", "https://app.test"], ["wildcard", "*"]]) {
    await context.test(name, async () => {
      const response = await worker.fetch(
        chatRequest(validBody(), { Origin: "https://evil.test" }),
        baseEnv({ ALLOWED_ORIGIN: configuredOrigin }),
      );
      assert.equal(response.status, 403);
      assert.equal(response.headers.get("access-control-allow-origin"), null);
    });
  }
});

test("CORS preflight is narrow and fail-closed", async (context) => {
  await context.test("allowed preflight", async () => {
    const response = await worker.fetch(preflightRequest(), baseEnv({ ALLOWED_ORIGIN: "https://app.test" }));
    assert.equal(response.status, 204);
    assert.equal(response.headers.get("access-control-allow-origin"), "https://app.test");
    assert.equal(response.headers.get("access-control-allow-methods"), "POST, OPTIONS");
    assert.equal(response.headers.get("cache-control"), "no-store");
  });

  await context.test("unconfigured origin", async () => {
    const response = await worker.fetch(preflightRequest(), baseEnv());
    assert.equal(response.status, 403);
    assert.equal(response.headers.get("access-control-allow-origin"), null);
  });

  await context.test("unapproved header", async () => {
    const response = await worker.fetch(preflightRequest({
      "Access-Control-Request-Headers": "Authorization, X-Admin",
    }), baseEnv({ ALLOWED_ORIGIN: "https://app.test" }));
    assert.equal(response.status, 403);
  });
});

test("health checks are unauthenticated, uncached, and native-only by default", async () => {
  const response = await worker.fetch(new Request("https://worker.test/health"), {});
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true });
  assert.equal(response.headers.get("cache-control"), "no-store");
  assert.equal(response.headers.get("access-control-allow-origin"), null);
});

async function readJSON(relativePath) {
  return JSON.parse(
    await readFile(new URL(relativePath, import.meta.url), "utf8"),
  );
}

function compareStableVersions(left, right) {
  const parse = (version) => {
    const match = /^(\d+)\.(\d+)\.(\d+)$/.exec(version);
    assert.ok(match, `${version} must be a stable semantic version`);
    return match.slice(1).map(Number);
  };
  const leftParts = parse(left);
  const rightParts = parse(right);

  for (let index = 0; index < leftParts.length; index += 1) {
    if (leftParts[index] !== rightParts[index]) {
      return leftParts[index] - rightParts[index];
    }
  }
  return 0;
}

function validBody(model = "openai/test-model") {
  return {
    model,
    messages: [
      { role: "system", content: "Extract health data." },
      { role: "user", content: "Tokenized report." },
    ],
  };
}

function strictResponseFormat() {
  return {
    type: "json_schema",
    json_schema: {
      name: "health_document_extraction",
      strict: true,
      schema: { type: "object" },
    },
  };
}

function baseEnv(overrides = {}) {
  return {
    OPENROUTER_API_KEY: "test-key",
    OPENROUTER_PROXY_AUTH_TOKEN: AUTH_TOKEN,
    OPENROUTER_MODEL: "google/fallback-model",
    ALLOWED_MODELS: "google/fallback-model,openai/test-model",
    CLIENT_RATE_LIMITER: limiter(true),
    IP_RATE_LIMITER: limiter(true),
    ...overrides,
  };
}

function limiter(success, seenKeys = []) {
  return {
    async limit({ key }) {
      seenKeys.push(key);
      return { success };
    },
  };
}

function chatRequest(body, headers = {}, rawBody = false) {
  return new Request(CHAT_URL, {
    method: "POST",
    headers: {
      "Authorization": `Bearer ${AUTH_TOKEN}`,
      "Content-Type": "application/json",
      "CF-Connecting-IP": CLIENT_IP,
      ...headers,
    },
    body: rawBody ? body : JSON.stringify(body),
  });
}

function preflightRequest(headers = {}) {
  return new Request(CHAT_URL, {
    method: "OPTIONS",
    headers: {
      "Origin": "https://app.test",
      "Access-Control-Request-Method": "POST",
      "Access-Control-Request-Headers": "Authorization, Content-Type, X-Client-ID",
      ...headers,
    },
  });
}

function upstreamJSON(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

async function withFetch(replacement, operation) {
  const originalFetch = globalThis.fetch;
  globalThis.fetch = replacement;
  try {
    return await operation();
  } finally {
    globalThis.fetch = originalFetch;
  }
}
