import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { checkDeployedModels } from "./check-deployed-models.mjs";
import {
  makeProbeBody,
  parseConfiguredModels,
  parseProbeContent,
  PROBE_MAX_TOKENS,
  validateModels,
} from "./check-openrouter-models.mjs";

const models = ["google/gemini-3.8-flash", "openai/gpt-6-luna"];

test("app catalog and separate Worker allowlists contain the same models on the correct routes", async () => {
  const [source, configuration] = await Promise.all([
    readFile(new URL("../Sources/HealthDataImporterCore/HostedImportModel.swift", import.meta.url), "utf8"),
    readFile(new URL("../Backend/openrouter-worker/wrangler.jsonc", import.meta.url), "utf8").then(JSON.parse),
  ]);
  const modelSwitch = source.match(/public var modelID:[\s\S]+?public var displayName/)?.[0];
  assert.ok(modelSwitch, "HostedImportModel.modelID switch must remain discoverable");
  const appModels = [...modelSwitch.matchAll(/case \.(\w+): "([^"]+\/[^"]+)"/g)].map((match) => ({ name: match[1], id: match[2] }));
  const extractionSwitch = source.match(/var usesExtractionsAPI: Bool \{([^}]+)\}/)?.[1];
  assert.ok(extractionSwitch, "Extraction routing must remain discoverable");
  const extractionNames = new Set([...extractionSwitch.matchAll(/self == \.(\w+)/g)].map((match) => match[1]));
  const chatModels = parseConfiguredModels(configuration);
  const extractionModels = parseConfiguredModels(configuration, "ALLOWED_EXTRACTION_MODELS");
  assert.deepEqual(chatModels, appModels.filter((model) => !extractionNames.has(model.name)).map((model) => model.id));
  assert.deepEqual(extractionModels, appModels.filter((model) => extractionNames.has(model.name)).map((model) => model.id));
  assert.equal(new Set([...chatModels, ...extractionModels]).size, appModels.length, "Each model must have exactly one allowed route");
});

test("configured models are unique, ordered, and structurally valid", () => {
  assert.deepEqual(parseConfiguredModels({ vars: { ALLOWED_MODELS: models.join(",") } }), models);
  assert.throws(() => parseConfiguredModels({ vars: {} }), /must define/);
  assert.throws(() => parseConfiguredModels({ vars: { ALLOWED_MODELS: "not-a-model" } }), /invalid/);
  assert.throws(() => parseConfiguredModels({ vars: { ALLOWED_MODELS: `${models[0]},${models[0]}` } }), /duplicate/);
});

test("extraction allowlist has the same validation and cannot be probed as chat", () => {
  const key = "ALLOWED_EXTRACTION_MODELS";
  const extractors = ["scaledown/extract", "cloudflare/clairic"];
  assert.deepEqual(parseConfiguredModels({ vars: { [key]: extractors.join(",") } }, key), extractors);
  assert.throws(() => parseConfiguredModels({ vars: {} }, key), /must define/);
  assert.throws(() => parseConfiguredModels({ vars: { [key]: "invalid" } }, key), /invalid/);
  assert.throws(() => parseConfiguredModels({ vars: { [key]: "scaledown/extract,scaledown/extract" } }, key), /duplicate/);
  for (const model of extractors) assert.throws(() => makeProbeBody(model), /requires the Extractions API/);
});

test("probe uses a tiny fictional strict-schema request", () => {
  const body = makeProbeBody(models[0]);
  assert.equal(body.model, models[0]);
  assert.equal(body.max_tokens, PROBE_MAX_TOKENS);
  assert.ok(PROBE_MAX_TOKENS <= 128);
  assert.deepEqual(body.messages, [{ role: "user", content: "Return JSON with ok set to true." }]);
  assert.equal(body.response_format.json_schema.strict, true);
  assert.deepEqual(body.response_format.json_schema.schema.required, ["ok"]);
  assert.equal(body.provider.require_parameters, true);
});

test("probe response must satisfy the exact schema", () => {
  assert.deepEqual(parseProbeContent({ choices: [{ message: { content: '{"ok":true}' } }], usage: { total_tokens: 12 } }), { total_tokens: 12 });
  assert.throws(() => parseProbeContent({ choices: [{ message: { content: '{"ok":false}' } }] }), /availability schema/);
  assert.throws(() => parseProbeContent({ choices: [] }), /text content/);
});

test("catalog-only validation sends no paid inference request", async () => {
  const calls = [];
  const result = await validateModels({
    apiKey: "test-key",
    models,
    catalogOnly: true,
    log: () => {},
    fetchJSON: async (url, options) => {
      calls.push({ url, options });
      return { data: models.map((id) => ({ id })) };
    },
  });
  assert.deepEqual(result, { checked: 2, probed: 0, totalTokens: 0 });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].options.headers.Authorization, "Bearer test-key");
});

test("live validation probes every model once without retrying", async () => {
  const requests = [];
  const result = await validateModels({
    apiKey: "test-key",
    models,
    log: () => {},
    fetchJSON: async (url, options) => {
      requests.push({ url, options });
      if (!options.method) return { data: models.map((id) => ({ id })) };
      return { choices: [{ message: { content: '{"ok":true}' } }], usage: { total_tokens: 11 } };
    },
  });
  assert.deepEqual(result, { checked: 2, probed: 2, totalTokens: 22 });
  assert.equal(requests.length, 3);
  assert.deepEqual(requests.slice(1).map((request) => JSON.parse(request.options.body).model), models);
});

test("validation fails before inference when the key cannot see a configured model", async () => {
  let calls = 0;
  await assert.rejects(validateModels({
    apiKey: "test-key",
    models,
    log: () => {},
    fetchJSON: async () => {
      calls += 1;
      return { data: [{ id: models[0] }] };
    },
  }), new RegExp(models[1].replace(".", "\\.")));
  assert.equal(calls, 1);
});

test("live failures name the exact model and do not retry", async () => {
  let calls = 0;
  await assert.rejects(validateModels({
    apiKey: "test-key",
    models,
    log: () => {},
    fetchJSON: async (_url, options) => {
      calls += 1;
      if (!options.method) return { data: models.map((id) => ({ id })) };
      throw new Error("HTTP 403");
    },
  }), new RegExp(`${models[0]}: HTTP 403`));
  assert.equal(calls, 2);
});

test("app rollout stops when even a one-percent deployment lacks a picker model", async () => {
  const config = JSON.parse(await readFile(new URL("../Backend/openrouter-worker/wrangler.jsonc", import.meta.url), "utf8"));
  const ids = ["11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222"];
  const deployment = { deployments: [{ id: "split", versions: ids.map((version_id, i) => ({
    version_id, percentage: i ? 1 : 99,
  })) }] };
  const env = { CLOUDFLARE_ACCOUNT_ID: "a".repeat(32), CLOUDFLARE_API_TOKEN: "test-only" };
  const verify = minorityModels => checkDeployedModels(config, env, async url => {
    const id = url.split("/").at(-1);
    if (id === "deployments") return Response.json({ success: true, result: deployment });
    assert.ok(ids.includes(id));
    const bindings = [
      { name: "ALLOWED_MODELS", type: "plain_text", text: config.vars.ALLOWED_MODELS },
      { name: "ALLOWED_EXTRACTION_MODELS", type: "plain_text",
        text: id === ids[1] ? minorityModels : config.vars.ALLOWED_EXTRACTION_MODELS },
    ];
    return Response.json({ success: true, result: { id, resources: { bindings } } });
  });
  const models = parseConfiguredModels(config, "ALLOWED_EXTRACTION_MODELS");
  for (const single of models) await assert.rejects(verify(single), /ALLOWED_EXTRACTION_MODELS.*1 missing/);
  assert.equal((await verify(models.join(","))).versionsChecked, 2);
});
