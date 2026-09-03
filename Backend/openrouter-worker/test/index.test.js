import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import worker from "../src/index.js";

const AUTH_TOKEN = "test-proxy-auth-token-at-least-32-characters";
const CHAT_URL = "https://worker.test/v1/chat/completions";
const CLIENT_IP = "203.0.113.7";

test("production catalog allows exactly the three versioned models without substituting", async () => {
  const configuration = await readJSON("../wrangler.jsonc");
  const models = ["google/gemini-2.5-flash-lite", "anthropic/claude-sonnet-5", "openai/gpt-5.4"];
  assert.deepEqual(configuration.vars.ALLOWED_MODELS.split(","), models);
  const env = { ...baseEnv(), ...configuration.vars };
  for (const model of models) {
    let forwardedModel;
    const response = await withFetch(async (_url, options) => {
      forwardedModel = JSON.parse(options.body).model;
      return upstreamJSON({ choices: [] });
    }, () => worker.fetch(chatRequest({ ...validBody(), model }), env));
    assert.equal(response.status, 200);
    assert.equal(forwardedModel, model);
  }
  for (const model of ["openai/auto", "anthropic/claude-sonnet-5:free", "google/gemini-latest", "retired-model"]) {
    const response = await withFetch(() => assert.fail("unlisted model reached upstream"),
      () => worker.fetch(chatRequest({ ...validBody(), model }), env));
    assert.equal(response.status, 400);
  }
});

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

test("npm test enforces production Worker coverage", async () => {
  const manifest = await readJSON("../package.json");
  const script = manifest.scripts?.test || "";

  assert.match(script, /--experimental-test-coverage/);
  assert.match(script, /--test-coverage-include=src\/\*\*\/\*\.js/);
  assert.match(script, /--test-coverage-lines=\d+/);
  assert.match(script, /--test-coverage-functions=\d+/);
  assert.match(script, /--test-coverage-branches=\d+/);
  assert.doesNotMatch(script, /--test-coverage-exclude/);
});

test("unsupported routes and methods return narrow responses", async (context) => {
  const cases = [
    ["unknown path", new Request("https://worker.test/missing"), 404, "Not found.", null],
    ["OPTIONS on unknown path", new Request("https://worker.test/missing", { method: "OPTIONS" }), 404, "Not found.", null],
    ["wrong chat method", new Request(CHAT_URL), 405, "Method not allowed.", "POST, OPTIONS"],
    ["POST to health", new Request("https://worker.test/health", { method: "POST" }), 404, "Not found.", null],
  ];

  for (const [name, request, status, expectedError, allow] of cases) {
    await context.test(name, async () => {
      const response = await worker.fetch(request, baseEnv());
      assert.equal(response.status, status);
      assert.deepEqual(await response.json(), { error: expectedError });
      assert.equal(response.headers.get("allow"), allow);
    });
  }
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

test("successful upstream status and allowlisted headers are preserved", async () => {
  const response = await withFetch(
    async () => upstreamJSON({ choices: [] }, 201, {
      "Content-Type": "application/json; charset=utf-8",
      "X-Request-ID": "request-123",
      "X-RateLimit-Remaining": "19",
      "Retry-After": "2",
      "Set-Cookie": "private=value",
      "Server": "private-upstream",
      "Cache-Control": "public, max-age=3600",
      "Access-Control-Allow-Origin": "https://evil.test",
    }),
    () => worker.fetch(chatRequest(validBody()), baseEnv()),
  );

  assert.equal(response.status, 201);
  assert.equal(response.headers.get("content-type"), "application/json; charset=utf-8");
  assert.equal(response.headers.get("x-request-id"), "request-123");
  assert.equal(response.headers.get("x-ratelimit-remaining"), "19");
  assert.equal(response.headers.get("retry-after"), "2");
  assert.equal(response.headers.get("set-cookie"), null);
  assert.equal(response.headers.get("server"), null);
  assert.equal(response.headers.get("cache-control"), "no-store");
  assert.equal(response.headers.get("access-control-allow-origin"), null);
  assert.equal(response.headers.get("x-content-type-options"), "nosniff");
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
      name: "authorization scheme is case-sensitive",
      request: () => chatRequest(validBody(), { Authorization: `bearer ${AUTH_TOKEN}` }),
      env: baseEnv(),
      status: 401,
      error: "Unauthorized.",
    },
    {
      name: "authorization scheme requires a space",
      request: () => chatRequest(validBody(), { Authorization: `Bearer\t${AUTH_TOKEN}` }),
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
    {
      name: "malformed quota binding",
      request: () => chatRequest(validBody()),
      env: baseEnv({ IP_RATE_LIMITER: {} }),
      status: 500,
      error: "IP_RATE_LIMITER is not configured.",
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

test("bearer tokens accept value whitespace at the minimum secure length", async () => {
  const token = "x".repeat(32);
  const response = await withFetch(
    async () => upstreamJSON({ choices: [] }),
    () => worker.fetch(chatRequest(validBody(), {
      Authorization: `Bearer     ${token}   `,
    }), baseEnv({ OPENROUTER_PROXY_AUTH_TOKEN: token })),
  );

  assert.equal(response.status, 200);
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
      name: "unsafe integer content length",
      request: () => chatRequest("{}", { "Content-Length": "9007199254740992" }, true),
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
      name: "streamed oversized body with failed cancellation",
      request: () => rejectingCancelChatRequest(),
      status: 413,
      error: "Request body is too large.",
    },
    {
      name: "wrong content type",
      request: () => chatRequest("plain", { "Content-Type": "text/plain" }, true),
      status: 415,
      error: "Content-Type must be application/json.",
    },
    {
      name: "missing body",
      request: () => bodylessChatRequest(),
      status: 400,
      error: "Request body must contain JSON.",
    },
    {
      name: "invalid UTF-8",
      request: () => byteChatRequest(new Uint8Array([0xc3, 0x28])),
      status: 400,
      error: "Request body must be valid UTF-8 JSON.",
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
    ["empty model", { ...validBody(), model: "" }, "Model is invalid."],
    ["oversized model", { ...validBody(), model: `openai/${"x".repeat(201)}` }, "Model is invalid."],
    ["malformed model", { ...validBody(), model: "not-a-model" }, "Model is invalid."],
    ["unknown field", { ...validBody(), plugins: [] }, "Unsupported request field: plugins."],
    ["array body", [], "Request body must be a JSON object."],
    ["missing messages", { model: "openai/test-model" }, "Messages must contain between 1 and 4 entries."],
    ["too many messages", { ...validBody(), messages: Array.from({ length: 5 }, () => ({ role: "user", content: "test" })) }, "Messages must contain between 1 and 4 entries."],
    ["non-object message", { ...validBody(), messages: [null] }, "Each message must be an object."],
    ["message fields", { ...validBody(), messages: [{ role: "user", content: "test", name: "patient" }] }, "Each message must contain only role and content."],
    ["message role", { ...validBody(), messages: [{ role: "assistant", content: "test" }] }, "Message role must be system or user."],
    ["empty message", { ...validBody(), messages: [{ role: "user", content: "" }] }, "Message content must be a non-empty string."],
    ["non-string message", { ...validBody(), messages: [{ role: "user", content: 42 }] }, "Message content must be a non-empty string."],
    ["temperature range", { ...validBody(), temperature: 2.1 }, "temperature is outside its allowed range."],
    ["temperature type", { ...validBody(), temperature: "0" }, "temperature is outside its allowed range."],
    ["top-p range", { ...validBody(), top_p: 0 }, "top_p is outside its allowed range."],
    ["seed integer", { ...validBody(), seed: 1.5 }, "seed is outside its allowed range."],
    ["max-token range", { ...validBody(), max_tokens: 0 }, "max_tokens is outside its allowed range."],
    ["response format object", { ...validBody(), response_format: [] }, "response_format must be an object."],
    ["response format fields", { ...validBody(), response_format: { ...strictResponseFormat(), extra: true } }, "response_format contains unsupported fields."],
    ["response format type", { ...validBody(), response_format: { ...strictResponseFormat(), type: "json_object" } }, "response_format.type must be json_schema."],
    ["JSON schema object", { ...validBody(), response_format: { type: "json_schema", json_schema: [] } }, "response_format.json_schema must be an object."],
    ["JSON schema fields", { ...validBody(), response_format: { type: "json_schema", json_schema: { ...strictResponseFormat().json_schema, extra: true } } }, "response_format.json_schema contains unsupported fields."],
    ["JSON schema name", { ...validBody(), response_format: { type: "json_schema", json_schema: { ...strictResponseFormat().json_schema, name: "" } } }, "response_format.json_schema.name must be a non-empty string."],
    ["JSON schema strict", { ...validBody(), response_format: { type: "json_schema", json_schema: { ...strictResponseFormat().json_schema, strict: false } } }, "response_format.json_schema.strict must be true."],
    ["JSON schema value", { ...validBody(), response_format: { type: "json_schema", json_schema: { ...strictResponseFormat().json_schema, schema: [] } } }, "response_format.json_schema.schema must be an object."],
    ["provider object", { ...validBody(), provider: [] }, "provider must be an object."],
    ["provider fields", { ...validBody(), provider: { require_parameters: true, extra: true } }, "provider contains unsupported fields."],
    ["provider option", { ...validBody(), provider: { require_parameters: false } }, "provider.require_parameters must be true."],
  ];

  for (const [name, body, expectedError] of cases) {
    await context.test(name, async () => {
      const response = await worker.fetch(chatRequest(body), baseEnv());
      assert.equal(response.status, 400);
      assert.deepEqual(await response.json(), { error: expectedError });
    });
  }

  for (const [name, allowedModels] of [["empty", " , "], ["malformed", "not-a-model"]]) {
    await context.test(`${name} configured model allowlist`, async () => {
      const response = await worker.fetch(chatRequest(validBody()), baseEnv({ ALLOWED_MODELS: allowedModels }));
      assert.equal(response.status, 500);
      assert.deepEqual(await response.json(), { error: "Worker model allowlist is not configured securely." });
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

  await context.test("client quota rejection", async () => {
    const keys = [];
    const response = await worker.fetch(
      chatRequest(validBody(), { "X-Client-ID": "device-session-1234" }),
      baseEnv({ CLIENT_RATE_LIMITER: limiter(false, keys) }),
    );
    assert.equal(response.status, 429);
    assert.deepEqual(keys, ["client:device-session-1234"]);
  });

  await context.test("invalid client ID", async () => {
    const response = await worker.fetch(
      chatRequest(validBody(), { "X-Client-ID": "patient@example.test" }),
      baseEnv(),
    );
    assert.equal(response.status, 400);
    assert.deepEqual(await response.json(), { error: "X-Client-ID is invalid." });
  });

  await context.test("missing client identity", async () => {
    const response = await worker.fetch(
      chatRequest(validBody(), { "CF-Connecting-IP": "" }),
      baseEnv(),
    );
    assert.equal(response.status, 400);
    assert.deepEqual(await response.json(), { error: "Client identity is unavailable for quota enforcement." });
  });

  await context.test("client-only identity", async () => {
    const keys = [];
    const response = await withFetch(
      async () => upstreamJSON({ choices: [] }),
      () => worker.fetch(chatRequest(validBody(), {
        "CF-Connecting-IP": "",
        "X-Client-ID": "device-session-1234",
      }), baseEnv({ CLIENT_RATE_LIMITER: limiter(true, keys) })),
    );
    assert.equal(response.status, 200);
    assert.deepEqual(keys, ["client:device-session-1234"]);
  });
});

test("upstream failures are normalized without forwarding private details", async (context) => {
  const privateText = "sk-secret patient blood pressure 120/80";

  await context.test("upstream HTTP failure", async () => {
    const { result: response, logs } = await withConsoleError(() => withFetch(
      async () => upstreamJSON({ error: privateText }, 429),
      () => worker.fetch(chatRequest(validBody()), baseEnv()),
    ));
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: "Model provider request failed." });
    assertPrivateTextAbsent(logs, privateText);
  });

  await context.test("upstream transport failure", async () => {
    const { result: response, logs } = await withConsoleError(() => withFetch(
      async () => { throw new Error(privateText); },
      () => worker.fetch(chatRequest(validBody()), baseEnv()),
    ));
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: "Model provider request failed." });
    assertPrivateTextAbsent(logs, privateText);
  });

  for (const [name, headers] of [
    ["non-JSON response", { "Content-Type": `text/plain; detail=${privateText}` }],
    ["missing content type", {}],
  ]) {
    await context.test(name, async () => {
      const { result: response, logs } = await withConsoleError(() => withFetch(
        async () => new Response(new TextEncoder().encode(privateText), { status: 200, headers }),
        () => worker.fetch(chatRequest(validBody()), baseEnv()),
      ));
      assert.equal(response.status, 502);
      assert.deepEqual(await response.json(), { error: "Model provider returned an invalid response." });
      assertPrivateTextAbsent(logs, privateText);
    });
  }

  await context.test("unexpected internal failure", async () => {
    const { result: response, logs } = await withConsoleError(() => worker.fetch(
      chatRequest(validBody()),
      baseEnv({ IP_RATE_LIMITER: {
        async limit() {
          throw new Error(privateText);
        },
      } }),
    ));
    assert.equal(response.status, 500);
    assert.deepEqual(await response.json(), { error: "Request failed." });
    assertPrivateTextAbsent(logs, privateText);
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

  await context.test("wrong requested method", async () => {
    const response = await worker.fetch(preflightRequest({
      "Access-Control-Request-Method": "GET",
    }), baseEnv({ ALLOWED_ORIGIN: "https://app.test" }));
    assert.equal(response.status, 405);
    assert.equal(response.headers.get("allow"), "POST, OPTIONS");
    assert.deepEqual(await response.json(), { error: "CORS method is not allowed." });
  });

  await context.test("missing origin", async () => {
    const response = await worker.fetch(preflightRequest({ Origin: "" }), baseEnv({
      ALLOWED_ORIGIN: "https://app.test",
    }));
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

test("health checks enforce configured browser origins", async () => {
  const allowed = await worker.fetch(new Request("https://worker.test/health", {
    headers: { Origin: "https://app.test" },
  }), baseEnv({ ALLOWED_ORIGIN: " https://app.test " }));
  assert.equal(allowed.status, 200);
  assert.equal(allowed.headers.get("access-control-allow-origin"), "https://app.test");

  const denied = await worker.fetch(new Request("https://worker.test/health", {
    headers: { Origin: "https://evil.test" },
  }), baseEnv({ ALLOWED_ORIGIN: "https://app.test" }));
  assert.equal(denied.status, 403);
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

function bodylessChatRequest(headers = {}) {
  return new Request(CHAT_URL, {
    method: "POST",
    headers: chatHeaders(headers),
  });
}

function byteChatRequest(body, headers = {}) {
  return new Request(CHAT_URL, {
    method: "POST",
    headers: chatHeaders(headers),
    body,
  });
}

function rejectingCancelChatRequest() {
  return {
    url: CHAT_URL,
    method: "POST",
    headers: new Headers(chatHeaders()),
    body: {
      getReader() {
        return {
          async read() {
            return { done: false, value: new Uint8Array(1_500_001) };
          },
          async cancel() {
            throw new Error("simulated cancellation failure");
          },
        };
      },
    },
  };
}

function chatHeaders(overrides = {}) {
  return {
    "Authorization": `Bearer ${AUTH_TOKEN}`,
    "Content-Type": "application/json",
    "CF-Connecting-IP": CLIENT_IP,
    ...overrides,
  };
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

function upstreamJSON(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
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

async function withConsoleError(operation) {
  const originalConsoleError = console.error;
  const logs = [];
  console.error = (...values) => {
    logs.push(values.map(String).join(" "));
  };
  try {
    return { result: await operation(), logs };
  } finally {
    console.error = originalConsoleError;
  }
}

function assertPrivateTextAbsent(logs, privateText) {
  const output = logs.join("\n");
  assert.ok(logs.length > 0, "failure must produce a redacted operational log");
  assert.equal(output.includes(privateText), false);
  assert.equal(output.includes("sk-secret"), false);
  assert.equal(output.includes("blood pressure"), false);
  assert.doesNotThrow(() => logs.forEach((entry) => JSON.parse(entry)));
}
