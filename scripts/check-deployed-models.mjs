#!/usr/bin/env node

import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { parseConfiguredModels } from "./check-openrouter-models.mjs";

function activeDeployment(payload) {
  const deployment = payload?.deployments?.[0];
  const versions = deployment?.versions;
  if (typeof deployment?.id !== "string" || !Array.isArray(versions) || !versions.length
      || versions.some(v => !/^[a-f0-9-]{36}$/i.test(v.version_id)
        || !Number.isFinite(v.percentage) || v.percentage <= 0 || v.percentage > 100)
      || new Set(versions.map(v => v.version_id)).size !== versions.length
      || Math.abs(versions.reduce((sum, v) => sum + v.percentage, 0) - 100) > 0.000001) {
    throw new Error("Cloudflare did not return a valid active deployment.");
  }
  return { id: deployment.id, versions: versions.map(v => ({
    version_id: v.version_id, percentage: v.percentage,
  })).sort((a, b) => a.version_id.localeCompare(b.version_id)) };
}

export async function checkDeployedModels(configuration, environment, fetchImplementation = fetch) {
  const chat = parseConfiguredModels(configuration);
  const extraction = parseConfiguredModels(configuration, "ALLOWED_EXTRACTION_MODELS").sort();
  if (extraction.length !== 2 || extraction[0] !== "cloudflare/clairic" || extraction[1] !== "scaledown/extract"
      || extraction.some(model => chat.includes(model))) {
    throw new Error("ALLOWED_EXTRACTION_MODELS must contain only ScaleDown Extract and Clairic, separate from chat.");
  }
  const intended = [
    { key: "ALLOWED_MODELS", models: chat.sort() },
    { key: "ALLOWED_EXTRACTION_MODELS", models: extraction },
  ];
  const account = environment.CLOUDFLARE_ACCOUNT_ID;
  const token = environment.CLOUDFLARE_API_TOKEN?.trim();
  const worker = configuration.name;
  if (!/^[a-f0-9]{32}$/i.test(account ?? "") || !token
      || typeof worker !== "string" || !/^[a-z0-9][a-z0-9_-]*$/i.test(worker)) {
    throw new Error("A Cloudflare account ID, API token and valid configured Worker name are required.");
  }
  const base = `https://api.cloudflare.com/client/v4/accounts/${account}/workers/scripts/${worker}`;
  async function get(path) {
    let response;
    try {
      response = await fetchImplementation(base + path, {
        method: "GET", headers: { Authorization: `Bearer ${token}` },
        redirect: "error", signal: AbortSignal.timeout(30_000),
      });
    } catch {
      throw new Error("Cloudflare configuration request could not complete.");
    }
    if (!response.ok) {
      await response.body?.cancel().catch(() => {});
      throw new Error(`Cloudflare configuration request returned HTTP ${response.status}.`);
    }
    let payload;
    try { payload = await response.json(); } catch {
      throw new Error("Cloudflare configuration response was not JSON.");
    }
    if (payload?.success !== true || !payload.result) {
      throw new Error("Cloudflare configuration response did not report success.");
    }
    return payload.result;
  }

  // Inspect every version receiving traffic, not just the newest uploaded version.
  const deployment = activeDeployment(await get("/deployments"));
  for (const { version_id: id } of deployment.versions) {
    const version = await get(`/versions/${id}`);
    const bindings = version?.resources?.bindings;
    for (const { key, models } of intended) {
      const matches = Array.isArray(bindings) ? bindings.filter(b => b?.name === key) : [];
      if (version?.id !== id || matches.length !== 1 || matches[0].type !== "plain_text") {
        throw new Error(`Active version is missing an unambiguous ${key} text binding.`);
      }
      let actual;
      try { actual = parseConfiguredModels({ vars: { [key]: matches[0].text } }, key).sort(); } catch {
        throw new Error(`Active version has an invalid ${key} binding.`);
      }
      if (JSON.stringify(actual) !== JSON.stringify(models)) {
        const missing = models.filter(m => !actual.includes(m)).length;
        const unexpected = actual.filter(m => !models.includes(m)).length;
        throw new Error(`Deployed ${key} model catalog differs: ${missing} missing, ${unexpected} unexpected models.`);
      }
    }
  }
  if (JSON.stringify(deployment) !== JSON.stringify(activeDeployment(await get("/deployments")))) {
    throw new Error("Active deployment changed during verification; run the check again.");
  }
  return { deploymentId: deployment.id, versionsChecked: deployment.versions.length,
    modelsChecked: intended.reduce((sum, entry) => sum + entry.models.length, 0), passed: true };
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    if (process.argv.length > 2) throw new Error("This check takes no arguments; use environment variables for credentials.");
    const config = JSON.parse(await readFile(new URL("../Backend/openrouter-worker/wrangler.jsonc", import.meta.url), "utf8"));
    console.log(JSON.stringify(await checkDeployedModels(config, process.env)));
  } catch (error) {
    console.error(`Deployed model check failed: ${error.message}`);
    process.exitCode = 1;
  }
}
