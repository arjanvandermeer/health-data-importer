import test from "node:test";
import assert from "node:assert/strict";
import { checkDeployedModels } from "./check-deployed-models.mjs";

const first = "11111111-1111-4111-8111-111111111111";
const second = "22222222-2222-4222-8222-222222222222";
const models = "google/gemini-2.5-flash-lite,openai/gpt-6-luna,openai/gpt-6.1-sol";
const extractors = "scaledown/extract,cloudflare/clairic";
const config = { name: "test-worker", vars: { ALLOWED_MODELS: models, ALLOWED_EXTRACTION_MODELS: extractors } };
const env = { CLOUDFLARE_ACCOUNT_ID: "a".repeat(32), CLOUDFLARE_API_TOKEN: "private-test-token" };
const deployment = (versions = [{ version_id: first, percentage: 100 }]) => ({ deployments: [{ id: "deployment-1", versions }] });
const version = (id = first, text = models) => ({ id, resources: { bindings: [
  { name: "ALLOWED_MODELS", type: "plain_text", text },
  { name: "ALLOWED_EXTRACTION_MODELS", type: "plain_text", text: extractors },
  { name: "UNRELATED_SECRET", type: "secret_text" },
] } });
const response = result => Response.json({ success: true, result });
function sequence(results) {
  const calls = [];
  return { calls, fetch: async (url, options) => {
    calls.push({ url, options });
    assert.equal(options.method, "GET");
    assert.equal(options.redirect, "error");
    assert.equal(options.headers.Authorization, `Bearer ${env.CLOUDFLARE_API_TOKEN}`);
    assert.ok(options.signal instanceof AbortSignal);
    assert.ok(url.startsWith("https://api.cloudflare.com/client/v4/accounts/"));
    assert.ok(results.length, "unexpected API request");
    return response(results.shift());
  } };
}

test("checks active version bindings, ignoring order and unrelated secrets", async () => {
  const api = sequence([deployment(), version(first, models.split(",").reverse().join(",")), deployment()]);
  assert.deepEqual(await checkDeployedModels(config, env, api.fetch), {
    deploymentId: "deployment-1", versionsChecked: 1, modelsChecked: 5, passed: true,
  });
  assert.ok(api.calls[1].url.endsWith(`/versions/${first}`));
  assert.equal(api.calls.length, 3);
});

test("regression: rejects the stale production allowlist missing both GPT models", async () => {
  const api = sequence([deployment(), version(first, "google/gemini-2.5-flash-lite")]);
  await assert.rejects(checkDeployedModels(config, env, api.fetch), /2 missing, 0 unexpected/);
});

test("verifies the separate extraction allowlist on every active version", async () => {
  const key = "ALLOWED_EXTRACTION_MODELS";
  const active = deployment([{ version_id: first, percentage: 90 }, { version_id: second, percentage: 10 }]);
  const good = sequence([active, version(first), version(second), active]);
  assert.deepEqual(await checkDeployedModels(config, env, good.fetch), {
    deploymentId: "deployment-1", versionsChecked: 2, modelsChecked: 5, passed: true,
  });
  const duplicate = version(second);
  duplicate.resources.bindings.push({ name: key, type: "plain_text", text: extractors });
  await assert.rejects(checkDeployedModels(config, env, sequence([active, version(), duplicate]).fetch), /unambiguous ALLOWED_EXTRACTION_MODELS/);
  for (const binding of [null,
    { name: key, type: "secret_text" },
    { name: key, type: "plain_text", text: "invalid" },
    { name: key, type: "plain_text", text: "scaledown/extract" },
    { name: key, type: "plain_text", text: `${extractors},other/unapproved` }]) {
    const stale = version(second);
    stale.resources.bindings = stale.resources.bindings.filter(item => item.name !== key);
    if (binding) stale.resources.bindings.push(binding);
    const api = sequence([active, version(first), stale]);
    await assert.rejects(checkDeployedModels(config, env, api.fetch), /ALLOWED_EXTRACTION_MODELS/);
  }
});

test("rejects unexpected models even when every intended model is present", async () => {
  const api = sequence([deployment(), version(first, `${models},other/unapproved`)]);
  await assert.rejects(checkDeployedModels(config, env, api.fetch), /0 missing, 1 unexpected/);
});

test("checks every traffic-bearing version in a gradual deployment", async () => {
  const active = deployment([{ version_id: first, percentage: 90 }, { version_id: second, percentage: 10 }]);
  const api = sequence([active, version(), version(second), active]);
  assert.equal((await checkDeployedModels(config, env, api.fetch)).versionsChecked, 2);
  const stale = sequence([active, version(), version(second, "google/gemini-2.5-flash-lite")]);
  await assert.rejects(checkDeployedModels(config, env, stale.fetch), /2 missing/);
});

test("fails closed when deployment changes during verification", async () => {
  const changed = deployment();
  changed.deployments[0].id = "deployment-2";
  const api = sequence([deployment(), version(), changed]);
  await assert.rejects(checkDeployedModels(config, env, api.fetch), /changed during verification/);
});

test("rejects malformed or missing deployment and binding evidence", async () => {
  for (const bad of [{}, { deployments: [] }, deployment([]), deployment([{ version_id: "../settings", percentage: 100 }]),
    deployment([{ version_id: first, percentage: 50 }]), deployment([{ version_id: first, percentage: 0 }]),
    deployment([{ version_id: first, percentage: 50 }, { version_id: first, percentage: 50 }])]) {
    await assert.rejects(checkDeployedModels(config, env, sequence([bad]).fetch), /valid active deployment/);
  }
  for (const bad of [{}, version(second), { id: first, resources: { bindings: [] } },
    { id: first, resources: { bindings: [...version().resources.bindings, ...version().resources.bindings] } },
    { id: first, resources: { bindings: [{ name: "ALLOWED_MODELS", type: "secret_text" }] } }]) {
    await assert.rejects(checkDeployedModels(config, env, sequence([deployment(), bad]).fetch), /unambiguous/);
  }
  for (const text of ["*", "", "other/model,other/model", null]) {
    await assert.rejects(checkDeployedModels(config, env, sequence([deployment(), version(first, text)]).fetch), /invalid ALLOWED_MODELS/);
  }
});

test("rejects invalid local settings before making requests", async () => {
  let calls = 0;
  const fetcher = async () => { calls++; };
  for (const environment of [{}, { ...env, CLOUDFLARE_API_TOKEN: " " }, { ...env, CLOUDFLARE_ACCOUNT_ID: "../bad" }]) {
    await assert.rejects(checkDeployedModels(config, environment, fetcher), /required/);
  }
  await assert.rejects(checkDeployedModels({ ...config, name: "../wrong" }, env, fetcher), /required/);
  await assert.rejects(checkDeployedModels({ name: config.name }, env, fetcher), /ALLOWED_MODELS/);
  assert.equal(calls, 0);
});

test("redacts transport and API failures", async () => {
  const sensitive = "private-test-token must never be echoed";
  const scenarios = [
    [async () => { throw new Error(sensitive); }, /could not complete/],
    [async () => new Response(sensitive, { status: 403 }), /HTTP 403/],
    [async () => new Response(sensitive), /not JSON/],
    [async () => Response.json({ success: false, errors: [{ message: sensitive }] }), /did not report success/],
  ];
  for (const [fetcher, message] of scenarios) {
    await assert.rejects(checkDeployedModels(config, env, fetcher), error => {
      assert.match(error.message, message);
      assert.ok(!error.message.includes(sensitive));
      return true;
    });
  }
});

test("release verification requires both exact extractor IDs before contacting Cloudflare", async () => {
  const api = sequence([]);
  for (const value of [undefined, "scaledown/extract", "cloudflare/clairic,other/model",
    "scaledown/extract,cloudflare/clairic,other/model"]) {
    const vars = { ALLOWED_MODELS: models, ALLOWED_EXTRACTION_MODELS: value };
    await assert.rejects(checkDeployedModels({ ...config, vars }, env, api.fetch), /ALLOWED_EXTRACTION_MODELS/);
  }
  const overlap = { ...config.vars, ALLOWED_MODELS: models + ",cloudflare/clairic" };
  await assert.rejects(checkDeployedModels({ ...config, vars: overlap }, env, api.fetch), /separate from chat/);
  assert.equal(api.calls.length, 0);
});
