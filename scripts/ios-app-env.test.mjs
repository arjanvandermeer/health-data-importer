import assert from "node:assert/strict";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";

const script = path.join(path.dirname(fileURLToPath(import.meta.url)), "generate-ios-app-env.sh");

test("disabled hosting strips shared configuration even from existing release output", () => {
  withTemporaryProject(root => {
    writeFileSync(path.join(root, ".env"), "OPENROUTER_PROXY_AUTH_TOKEN=fictional-file-secret\n");
    const environment = {
      ENABLE_HOSTED_MODEL: "NO",
      OPENROUTER_PROXY_AUTH_TOKEN: "fictional-environment-secret",
      OPENROUTER_ENDPOINT: "https://proxy.example/v1/chat/completions",
    };
    const first = runGeneration(root, { environment, requirement: "require-hosted" });
    assert.equal(first.result.status, 0, first.result.stderr);
    writeFileSync(first.output, "OPENROUTER_PROXY_AUTH_TOKEN=stale-secret\n");
    assert.equal(generate(root, { environment, requirement: "require-hosted" }), "LLM_PROVIDER=apple-foundation\n");
  });
});

test("invalid hosting build switch fails closed", () => {
  withTemporaryProject(root => {
    for (const value of ["maybe", ""]) {
      const { result } = runGeneration(root, { environment: { ENABLE_HOSTED_MODEL: value } });
      assert.equal(result.status, 2);
      assert.match(result.stderr, /ENABLE_HOSTED_MODEL must be YES or NO/);
    }
  });
});

function withTemporaryProject(run) {
  const root = mkdtempSync(path.join(tmpdir(), "health-data-importer-ios-env-"));
  try {
    run(root);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

function runGeneration(root, { environment = {}, requirement = "optional" } = {}) {
  const output = path.join(root, "Build", "HealthDataImporterIOS.app", "AppEnv.local");
  const result = spawnSync("bash", [script, root, output, requirement], {
    encoding: "utf8",
    env: { ...process.env, ...environment },
  });
  return { output, result };
}

function generate(root, options) {
  const { output, result } = runGeneration(root, options);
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

test("Xcode Cloud environment overrides local app configuration without copying the OpenRouter key", () => {
  withTemporaryProject(root => {
    writeFileSync(path.join(root, ".env"), [
      "OPENROUTER_ENDPOINT=https://local.example/v1/chat/completions",
      "OPENROUTER_PROXY_AUTH_TOKEN=local-token",
      "",
    ].join("\n"));

    assert.equal(generate(root, {
      environment: {
        LLM_PROVIDER: "openrouter",
        OPENROUTER_ENDPOINT: "https://worker.example/v1/chat/completions",
        OPENROUTER_MODEL: "google/gemini-2.5-flash-lite",
        OPENROUTER_PROXY_AUTH_TOKEN: "x".repeat(64),
        OPENROUTER_API_KEY: "must-never-enter-the-app-bundle",
      },
      requirement: "require-hosted",
    }), [
      "LLM_PROVIDER=openrouter",
      "OPENROUTER_ENDPOINT=https://worker.example/v1/chat/completions",
      "OPENROUTER_MODEL=google/gemini-2.5-flash-lite",
      `OPENROUTER_PROXY_AUTH_TOKEN=${"x".repeat(64)}`,
      "",
    ].join("\n"));
  });
});

test("release generation fails instead of shipping hosted mode without proxy configuration", () => {
  withTemporaryProject(root => {
    const { result } = runGeneration(root, { requirement: "require-hosted" });

    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /OPENROUTER_ENDPOINT/);
    assert.match(result.stderr, /OPENROUTER_PROXY_AUTH_TOKEN/);
  });
});

test("release generation rejects direct OpenRouter endpoints and short proxy tokens", () => {
  withTemporaryProject(root => {
    const { result } = runGeneration(root, {
      environment: {
        OPENROUTER_ENDPOINT: "https://openrouter.ai/api/v1/chat/completions",
        OPENROUTER_PROXY_AUTH_TOKEN: "too-short",
      },
      requirement: "require-hosted",
    });

    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /Cloudflare Worker proxy/);
    assert.match(result.stderr, /at least 32 characters/);
  });
});

test("iOS app env generation does not require an undeclared sibling temporary output", () => {
  withTemporaryProject(root => {
    const tools = path.join(root, "tools");
    mkdirSync(tools);
    const deniedMktemp = path.join(tools, "mktemp");
    writeFileSync(deniedMktemp, "#!/bin/sh\necho 'undeclared temporary output denied' >&2\nexit 91\n");
    chmodSync(deniedMktemp, 0o755);

    const output = path.join(root, "Build", "HealthDataImporterIOS.app", "AppEnv.local");
    const result = spawnSync("bash", [script, root, output, "optional"], {
      encoding: "utf8",
      env: { ...process.env, PATH: `${tools}:${process.env.PATH}` },
    });

    assert.equal(result.status, 0, result.stderr);
    assert.equal(readFileSync(output, "utf8"), "");
  });
});

for (const endpoint of [
  "https://OPENROUTER.AI/api/v1/chat/completions",
  "https://openrouter.ai:443/v1/chat/completions",
  "https://openrouter.ai",
  "https://openrouter.ai./v1/chat/completions",
  "https://",
  "https:///v1/chat/completions",
  "http://worker.example/v1/chat/completions",
  "https://user:secret@worker.example/v1/chat/completions",
  "https://worker.example/v1/chat/completions?token=secret",
  "https://worker.example/v1/chat/completions#secret",
  "https://worker.example/v1/chat/completions?",
  "https://worker.example/v1/chat/completions#",
  "https://worker.example",
  "https://worker.example/health",
  "https://worker.example/v1/chat/completions/",
  "https://worker.example:invalid/v1/chat/completions",
  "https://worker.example:/v1/chat/completions",
  "https://worker.example../v1/chat/completions",
  "https://worker.example:0/v1/chat/completions",
  "https://worker.example:65536/v1/chat/completions",
  "https://worker%.example/v1/chat/completions",
  "https://bad host.example/v1/chat/completions",
  "https://worker.example\\@openrouter.ai/v1/chat/completions",
]) {
  test(`release endpoint validation rejects ${endpoint}`, () => {
    withTemporaryProject(root => {
      const token = "synthetic-secret-proxy-token-".repeat(3);
      const { result } = runGeneration(root, {
        environment: { OPENROUTER_ENDPOINT: endpoint, OPENROUTER_PROXY_AUTH_TOKEN: token },
        requirement: "require-hosted",
      });
      assert.notEqual(result.status, 0);
      assert.match(result.stderr, /OPENROUTER_ENDPOINT/);
      assert.ok(!result.stderr.includes(endpoint));
      assert.ok(!result.stderr.includes(token));
      assert.ok(!result.stderr.includes("secret"));
    });
  });
}

for (const endpoint of [
  "https://worker.example/v1/chat/completions",
  "https://WORKER.example:443/v1/chat/completions",
  "https://worker.example:8443/v1/chat/completions",
]) {
  test(`release endpoint validation accepts a parsed proxy URL: ${endpoint}`, () => {
    withTemporaryProject(root => {
      const output = generate(root, {
        environment: { OPENROUTER_ENDPOINT: endpoint, OPENROUTER_PROXY_AUTH_TOKEN: "x".repeat(64) },
        requirement: "require-hosted",
      });
      assert.ok(output.includes(`OPENROUTER_ENDPOINT=${endpoint}\n`));
    });
  });
}
