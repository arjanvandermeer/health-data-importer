#!/usr/bin/env node

import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const OPENROUTER_MODELS_URL = "https://openrouter.ai/api/v1/models";
const OPENROUTER_CHAT_URL = "https://openrouter.ai/api/v1/chat/completions";
export const PROBE_MAX_TOKENS = 128;

export function parseConfiguredModels(configuration, key = "ALLOWED_MODELS") {
  const configured = configuration?.vars?.[key];
  if (typeof configured !== "string") {
    throw new Error(`wrangler.jsonc must define vars.${key}.`);
  }
  const models = configured.split(",").map((model) => model.trim()).filter(Boolean);
  if (models.length === 0 || models.some((model) => !/^[a-z0-9][a-z0-9._-]*\/[a-z0-9][a-z0-9._:-]*$/i.test(model))) {
    throw new Error(`vars.${key} contains an invalid model identifier.`);
  }
  if (new Set(models).size !== models.length) {
    throw new Error(`vars.${key} contains a duplicate model identifier.`);
  }
  return models;
}

export function makeProbeBody(model) {
  if (["scaledown/extract", "cloudflare/clairic"].includes(model)) {
    throw new Error("This model requires the Extractions API, not a chat probe.");
  }
  return {
    model,
    messages: [{ role: "user", content: "Return JSON with ok set to true." }],
    max_tokens: PROBE_MAX_TOKENS,
    response_format: {
      type: "json_schema",
      json_schema: {
        name: "availability_probe",
        strict: true,
        schema: {
          type: "object",
          properties: { ok: { type: "boolean" } },
          required: ["ok"],
          additionalProperties: false,
        },
      },
    },
    provider: { require_parameters: true },
  };
}

export function parseProbeContent(payload) {
  const content = payload?.choices?.[0]?.message?.content;
  if (typeof content !== "string") throw new Error("response did not contain text content");
  const parsed = JSON.parse(content);
  if (parsed?.ok !== true || Object.keys(parsed).length !== 1) {
    throw new Error("response did not satisfy the availability schema");
  }
  return payload.usage ?? null;
}

async function requestJSON(url, options) {
  const response = await fetch(url, { ...options, signal: AbortSignal.timeout(60_000) });
  let payload;
  try {
    payload = await response.json();
  } catch {
    throw new Error(`HTTP ${response.status} returned non-JSON data`);
  }
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return payload;
}

export async function validateModels({ apiKey, models, catalogOnly = false, fetchJSON = requestJSON, log = console.log }) {
  const headers = { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json", "X-Title": "health-data-importer-model-check" };
  const catalog = await fetchJSON(OPENROUTER_MODELS_URL, { headers });
  const visible = new Set(Array.isArray(catalog?.data) ? catalog.data.map((model) => model.id) : []);
  const missing = models.filter((model) => !visible.has(model));
  if (missing.length) throw new Error(`Models not visible to OpenRouter: ${missing.join(", ")}`);
  if (catalogOnly) return { checked: models.length, probed: 0, totalTokens: 0 };

  let totalTokens = 0;
  for (const model of models) {
    let usage;
    try {
      const payload = await fetchJSON(OPENROUTER_CHAT_URL, {
        method: "POST",
        headers,
        body: JSON.stringify(makeProbeBody(model)),
      });
      usage = parseProbeContent(payload);
    } catch (error) {
      throw new Error(`${model}: ${error.message}`);
    }
    totalTokens += Number.isFinite(usage?.total_tokens) ? usage.total_tokens : 0;
    log(`PASS ${model}${Number.isFinite(usage?.total_tokens) ? ` (${usage.total_tokens} tokens)` : ""}`);
  }
  return { checked: models.length, probed: models.length, totalTokens };
}

async function main() {
  const catalogOnly = process.argv.includes("--catalog-only");
  const unexpected = process.argv.slice(2).filter((argument) => argument !== "--catalog-only");
  if (unexpected.length) throw new Error(`Unknown argument: ${unexpected[0]}`);
  const apiKey = process.env.OPENROUTER_API_KEY?.trim();
  if (!apiKey) throw new Error("Set OPENROUTER_API_KEY before running this check.");
  const configPath = new URL("../Backend/openrouter-worker/wrangler.jsonc", import.meta.url);
  const configuration = JSON.parse(await readFile(configPath, "utf8"));
  const models = parseConfiguredModels(configuration);
  if (!catalogOnly) {
    console.log(`Running ${models.length} one-shot probes with at most ${PROBE_MAX_TOKENS} completion tokens each; no retries.`);
  }
  const result = await validateModels({ apiKey, models, catalogOnly });
  console.log(catalogOnly
    ? `Catalog visibility passed for ${result.checked} models; no inference requests were sent.`
    : `Live inference passed for ${result.probed} models; reported total tokens: ${result.totalTokens || "unavailable"}.`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main().catch((error) => {
    console.error(`OpenRouter model check failed: ${error.message}`);
    process.exitCode = 1;
  });
}
