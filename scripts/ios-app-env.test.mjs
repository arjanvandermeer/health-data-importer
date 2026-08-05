import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";

const script = path.join(path.dirname(fileURLToPath(import.meta.url)), "generate-ios-app-env.sh");

function withTemporaryProject(run) {
  const root = mkdtempSync(path.join(tmpdir(), "health-data-importer-ios-env-"));
  try {
    run(root);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

function generate(root) {
  const output = path.join(root, "Build", "HealthDataImporterIOS.app", "AppEnv.local");
  const result = spawnSync("bash", [script, root, output], { encoding: "utf8" });
  assert.equal(result.status, 0, result.stderr);
  return readFileSync(output, "utf8");
}

test("iOS app env generation allows only proxy-safe keys and applies local overrides", () => {
  withTemporaryProject(root => {
    writeFileSync(path.join(root, ".env"), [
      "LLM_PROVIDER=openrouter",
      "OPENROUTER_API_KEY=must-not-be-copied",
      "OPENROUTER_ENDPOINT=https://base.example/v1/chat/completions",
      "OPENROUTER_MODEL=base-model",
      "OPENROUTER_PROXY_AUTH_TOKEN=base-token",
      "UNRELATED_SECRET=must-not-be-copied",
      "",
    ].join("\n"));
    writeFileSync(path.join(root, "AppEnv.local"), [
      "export OPENROUTER_ENDPOINT=https://local.example/v1/chat/completions",
      "OPENROUTER_MODEL=local-model",
      "OPENROUTER_PROXY_AUTH_TOKEN=local-token",
      "",
    ].join("\n"));

    assert.equal(generate(root), [
      "LLM_PROVIDER=openrouter",
      "OPENROUTER_ENDPOINT=https://local.example/v1/chat/completions",
      "OPENROUTER_MODEL=local-model",
      "OPENROUTER_PROXY_AUTH_TOKEN=local-token",
      "",
    ].join("\n"));
  });
});

test("iOS app env generation succeeds without local configuration", () => {
  withTemporaryProject(root => {
    assert.equal(generate(root), "");
  });
});
