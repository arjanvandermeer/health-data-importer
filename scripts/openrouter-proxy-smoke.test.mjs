import assert from "node:assert/strict";
import test from "node:test";
import { checkOpenRouterProxy } from "./openrouter-proxy-smoke.mjs";

const environment = {
  OPENROUTER_ENDPOINT: "https://example.workers.dev/v1/chat/completions",
  OPENROUTER_PROXY_AUTH_TOKEN: "synthetic-proxy-token-".repeat(3),
};

test("proxy smoke requires authentication and sends only fixed synthetic content", async () => {
  const requests = [];
  const result = await checkOpenRouterProxy(environment, async (url, options) => {
    requests.push({ url, options });
    return requests.length === 1
      ? new Response("denied", { status: 401 })
      : Response.json({ choices: [{ message: { content: "OK" } }] });
  });
  assert.deepEqual(result, { unauthenticatedStatus: 401, authenticatedStatus: 200, passed: true });
  assert.equal(requests[0].options.headers.Authorization, undefined);
  assert.equal(requests[1].options.headers.Authorization, `Bearer ${environment.OPENROUTER_PROXY_AUTH_TOKEN}`);
  for (const { options } of requests) {
    assert.equal(options.redirect, "error");
    assert.ok(options.signal instanceof AbortSignal);
    assert.deepEqual(JSON.parse(options.body).messages, [{ role: "user", content: "Reply with exactly OK." }]);
    assert.ok(!options.body.includes(environment.OPENROUTER_PROXY_AUTH_TOKEN));
  }
});

test("proxy smoke rejects unsafe configuration before transmitting credentials", async () => {
  for (const endpoint of [undefined, "invalid", "http://example.workers.dev/v1/chat/completions", "https://openrouter.ai/api/v1/chat/completions", "https://example.workers.dev.evil.test/v1/chat/completions", "https://user:secret@example.workers.dev/v1/chat/completions", "https://example.workers.dev/v1/chat/completions?key=secret"]) {
    await assert.rejects(checkOpenRouterProxy({ ...environment, OPENROUTER_ENDPOINT: endpoint }, () => assert.fail("must not fetch")));
  }
  await assert.rejects(checkOpenRouterProxy({ ...environment, OPENROUTER_PROXY_AUTH_TOKEN: "short" }, () => assert.fail("must not fetch")));
});

test("proxy smoke stops when unauthenticated access is accepted", async () => {
  let calls = 0;
  await assert.rejects(checkOpenRouterProxy(environment, async () => {
    calls += 1;
    return new Response("unexpected", { status: 200 });
  }), /expected 401/);
  assert.equal(calls, 1);
});

test("proxy smoke errors do not disclose upstream bodies or transport details", async () => {
  const cases = [
    () => new Response("PRIVATE_UPSTREAM_MESSAGE", { status: 502 }),
    () => new Response("PRIVATE_NON_JSON"),
    () => Response.json({ choices: [{ message: { content: "PRIVATE_MODEL_OUTPUT" } }] }),
    () => Response.json({ choices: [{ message: { content: 42 } }] }),
    () => Response.json(null),
    () => { throw new Error("PRIVATE_TRANSPORT_ERROR"); },
  ];
  for (const response of cases) {
    let calls = 0;
    await assert.rejects(checkOpenRouterProxy(environment, async () => ++calls === 1
      ? new Response(null, { status: 401 }) : response()), error => {
      assert.ok(!error.message.includes("PRIVATE"));
      assert.ok(!error.message.includes(environment.OPENROUTER_PROXY_AUTH_TOKEN));
      return true;
    });
  }
});

test("proxy smoke redacts initial transport failures", async () => {
  await assert.rejects(checkOpenRouterProxy(environment, () => {
    throw new Error("PRIVATE_TRANSPORT_DETAILS");
  }), { message: "Unauthenticated smoke request could not complete." });
});
