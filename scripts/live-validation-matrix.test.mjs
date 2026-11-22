import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, existsSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";

const root = path.resolve(import.meta.dirname, "..");
const suites = ["liveModelMultipleMeasurementDates", "liveHostedCatalogRegression", "liveHostedWorkbookCatalogRegression"];
function run(overrides = {}) {
  const directory = mkdtempSync(path.join(tmpdir(), "live-matrix-test-"));
  const bin = path.join(directory, "bin");
  mkdirSync(bin);
  writeFileSync(path.join(bin, "swift"), `#!/bin/bash
printf '%s|%s|%s|%s|%s|%s|%s\\n' "$*" "$LIVE_MODEL_RUNS" "$LIVE_HOSTED_CATALOG_RUNS" "$LIVE_MODEL_PROVIDERS" "$LIVE_MODEL_REGRESSION_TESTS" "$LIVE_HOSTED_CATALOG_TESTS" "$LIVE_HOSTED_WORKBOOK_TESTS" >> "$MATRIX_CALLS"
echo "synthetic result: $3"
echo "selected model: $LIVE_WORKBOOK_MODEL"
if [[ "$3" == "$MATRIX_FAIL_SUITE" ]]; then exit 17; fi
`, { mode: 0o755 });
  writeFileSync(path.join(bin, "tee"), `#!/bin/bash
if [[ "$MATRIX_FAIL_LOG" == "1" ]]; then cat; exit 23; fi
exec /usr/bin/tee "$@"
`, { mode: 0o755 });
  try {
    const result = spawnSync("bash", [path.join(root, "scripts/run-live-validation-matrix.sh")], {
      encoding: "utf8", env: {
        PATH: `${bin}:${process.env.PATH}`, HOME: directory,
        OPENROUTER_API_KEY: "fictional-test-credential", LIVE_MODEL_RUNS: "5",
        LIVE_MODEL_PROVIDERS: "openrouter", LIVE_MATRIX_ARTIFACTS_DIR: path.join(directory, "artifacts"),
        MATRIX_CALLS: path.join(directory, "calls"), ...overrides,
      },
    });
    const calls = existsSync(path.join(directory, "calls")) ? readFileSync(path.join(directory, "calls"), "utf8").trim().split("\n") : [];
    const logs = suites.map(suite => {
      const file = path.join(directory, "artifacts", `${suite}.log`);
      return existsSync(file) ? readFileSync(file, "utf8") : null;
    });
    return { ...result, calls, logs };
  } finally { rmSync(directory, { recursive: true, force: true }); }
}

test("full matrix enables and runs each additional suite once with the predeclared repetitions", () => {
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.calls, suites.map(suite => `test --filter ${suite}|5|5|openrouter|1|1|1`));
  assert.ok(result.logs.every(log => log?.includes("synthetic result")));
  assert.doesNotMatch(result.stdout + result.stderr, /fictional-test-credential/);
});
for (const suite of suites) {
  test(`retains ${suite} failure, runs remaining suites, and never retries`, () => {
    const result = run({ MATRIX_FAIL_SUITE: suite });
    assert.equal(result.status, 1, result.stderr);
    assert.equal(result.calls.length, 3);
    assert.ok(result.logs.every(log => log?.includes("synthetic result")));
    assert.match(result.stdout, new RegExp(`${suite}: exit 17`));
  });
}
for (const count of ["0", "11", "-1", "1.5", "abc", "5;echo injected"]) {
  test(`rejects invalid repetition count ${count} before invoking Swift`, () => {
    const result = run({ LIVE_MODEL_RUNS: count });
    assert.equal(result.status, 2);
    assert.deepEqual(result.calls, []);
  });
}
for (const overrides of [ { OPENROUTER_API_KEY: undefined }, { OPENROUTER_API_KEY: "" }, { OPENROUTER_API_KEY: " \t" }, { LIVE_MODEL_PROVIDERS: "apple-foundation" } ]) {
  test(`rejects missing credentials or unsupported providers ${JSON.stringify(Object.keys(overrides))}`, () => {
    const result = run(overrides);
    assert.equal(result.status, 2);
    assert.deepEqual(result.calls, []);
  });
}

test("full matrix is opt-in, receives the canary credential and retains results on failure", () => {
  const workflow = readFileSync(path.join(root, ".github/workflows/live-model-canary.yml"), "utf8");
  assert.match(workflow, /suite:\n\s+description:[^\n]+\n\s+type: choice\n\s+default: canary\n\s+options:\n\s+- canary\n\s+- full-matrix/);
  const matrix = workflow.slice(workflow.indexOf("  full-matrix:"));
  assert.match(matrix, /if:.*workflow_dispatch.*full-matrix/);
  assert.match(matrix, /OPENROUTER_API_KEY: \$\{\{ secrets\.OPENROUTER_GITHUBPR_APIKEY \}\}/);
  assert.match(matrix, /run: bash scripts\/run-live-validation-matrix.sh/);
  assert.match(matrix, /if: always\(\)/);
  assert.match(matrix, /uses: actions\/upload-artifact@[a-f0-9]{40}/);
  assert.match(matrix, /retention-days: 14/);
});

test("failure to retain evidence fails the job even when all suites succeed", () => {
  const result = run({ MATRIX_FAIL_LOG: "1" });
  assert.equal(result.status, 1);
  assert.equal(result.calls.length, 3);
  assert.match(result.stderr, /Failed to retain live evidence/);
});

test("workbook-only executes only the predeclared model suite once and retains failure", () => {
  const result = run({ LIVE_MATRIX_SCOPE: "workbook-only", LIVE_WORKBOOK_MODEL: "google/gemini", MATRIX_FAIL_SUITE: suites[2] });
  assert.equal(result.status, 1);
  assert.deepEqual(result.calls, [`test --filter ${suites[2]}|5|5|openrouter|1|1|1`]);
  assert.equal(result.logs[0], null);
  assert.equal(result.logs[1], null);
  assert.match(result.logs[2], /selected model: google\/gemini/);
});

test("full matrix clears inherited model filtering", () => {
  const result = run({ LIVE_WORKBOOK_MODEL: "google/gemini" });
  assert.equal(result.status, 0);
  assert.equal(result.calls.length, 3);
  assert.ok(result.logs.every(log => !log.includes("google/gemini")));
});

for (const overrides of [{ LIVE_MATRIX_SCOPE: "unknown" }, { LIVE_MATRIX_SCOPE: "workbook-only" }]) {
  test(`invalid diagnostic scope fails before Swift: ${JSON.stringify(overrides)}`, () => {
    const result = run(overrides);
    assert.equal(result.status, 2);
    assert.deepEqual(result.calls, []);
  });
}

test("workbook-only dispatch passes model input through environment, not shell interpolation", () => {
  const workflow = readFileSync(path.join(root, ".github/workflows/live-model-canary.yml"), "utf8");
  assert.match(workflow, /inputs.suite != 'full-matrix' && inputs.suite != 'workbook-only'/);
  assert.match(workflow, /LIVE_MATRIX_SCOPE: \$\{\{ inputs.suite \}\}/);
  assert.match(workflow, /LIVE_WORKBOOK_MODEL: \$\{\{ inputs.workbook_model \}\}/);
  assert.doesNotMatch(workflow, /run:.*inputs.workbook_model/);
});

test("matrix execution times out before the job so failed-run artifacts can still upload", () => {
  const workflow = readFileSync(path.join(root, ".github/workflows/live-model-canary.yml"), "utf8");
  const matrix = workflow.slice(workflow.indexOf("  full-matrix:"));
  const jobMinutes = Number(matrix.match(/    timeout-minutes: (\d+)/)?.[1]);
  const stepMinutes = Number(matrix.match(/name: Run additional synthetic live suites\n\s+timeout-minutes: (\d+)/)?.[1]);
  assert.ok(Number.isFinite(stepMinutes) && stepMinutes > 0, "The inference step needs its own bounded deadline");
  assert.ok(jobMinutes - stepMinutes >= 10, "Leave at least ten minutes to retain evidence after a timeout");
});
