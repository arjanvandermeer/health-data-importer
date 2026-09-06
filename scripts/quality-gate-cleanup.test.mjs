import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import test from "node:test";

test("quality gate cleanup is safe before any temporary path exists", () => {
  const result = spawnSync("bash", ["scripts/quality-gate.sh"], {
    cwd: new URL("..", import.meta.url),
    env: { ...process.env, QUALITY_SCOPE: "intentional-invalid-scope" },
    encoding: "utf8",
  });

  assert.equal(result.status, 2);
  assert.match(result.stderr, /Unknown QUALITY_SCOPE/);
  assert.doesNotMatch(result.stderr, /unbound variable|temporary_paths/);
});

test("quality gate builds Swift outside the iCloud-synced repository", () => {
  const script = readFileSync(new URL("quality-gate.sh", import.meta.url), "utf8");
  assert.match(script, /mktemp -d .*health-data-importer-swift-scratch/);
  assert.match(script, /swift build --scratch-path "\$swift_scratch"/);
  assert.match(script, /swift test --scratch-path "\$swift_scratch" --enable-code-coverage/);
  assert.match(script, /swift test --scratch-path "\$swift_scratch" --show-codecov-path/);
  assert.match(script, /temporary_paths\+\=\("\$swift_scratch"\)/);
  assert.match(script, /CLANG_MODULE_CACHE_PATH="\$swift_scratch\/clang-module-cache"/);
  assert.match(script, /SWIFTPM_MODULECACHE_OVERRIDE="\$swift_scratch\/swiftpm-module-cache"/);
});
