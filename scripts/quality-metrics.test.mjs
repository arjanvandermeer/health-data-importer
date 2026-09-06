import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import { changedLineCoverage, criticalMinimums, evaluateCoverage, parseChangedLines } from "./check-coverage.mjs";
import { evaluateMutations, survivorMarkdown } from "./check-mutation-score.mjs";

function coverageReport(percent = 100) {
  const summary = {
    lines: { percent }, functions: { percent }, regions: { percent },
  };
  return {
    data: [{
      totals: summary,
      files: [...criticalMinimums.keys()].map(fileName => ({
        filename: `/repo/Sources/HealthDataImporterCore/${fileName}`,
        summary,
        segments: [[10, 1, 1, true, true, false], [11, 1, 0, true, true, false]],
      })),
    }],
  };
}

test("coverage enforces lines, functions, regions, and changed executable lines", () => {
  const changed = parseChangedLines("+++ b/Sources/HealthDataImporterCore/DocumentTokenizer.swift\n@@ -9,0 +10,2 @@\n+x\n+y");
  const result = evaluateCoverage(coverageReport(), { changedLines: changed });
  assert.deepEqual(result.failures, ["changed-line coverage 50.00% is below 90%"]);
  const file = coverageReport().data[0].files[1];
  assert.deepEqual(changedLineCoverage([file], changed), { executable: 2, covered: 1, percent: 50 });
});

test("coverage rejects a per-file region regression independently of line coverage", () => {
  const report = coverageReport();
  report.data[0].files[0].summary = {
    lines: { percent: 100 }, functions: { percent: 100 }, regions: { percent: 0 },
  };
  assert.ok(evaluateCoverage(report).failures.some(failure => failure.includes("regions coverage")));
});

test("mutation crashes are infrastructure failures and never assertion kills", () => {
  const result = evaluateMutations({ files: { "A.swift": { mutants: [
    { status: "Killed", line: 1 }, { status: "Crash", line: 2 }, { status: "Survived", line: 3 },
  ] } } }, 40);
  assert.equal(result.counts.Killed, 1);
  assert.equal(result.counts.InfrastructureCrash, 1);
  assert.ok(result.failures.some(failure => failure.includes("infrastructure crash")));
  assert.match(survivorMarkdown(result), /`A\.swift`.*3.*unknown mutation/);
});

test("timeouts lower mutation score instead of masquerading as killed", () => {
  const result = evaluateMutations({ files: { "B.swift": { mutants: [
    { status: "Killed" }, { status: "Timeout" }, { status: "Survived" },
  ] } } }, 40);
  assert.ok(Math.abs(result.score - 100 / 3) < 0.000_001);
  assert.ok(result.failures.some(failure => failure.includes("below 40%")));
});

test("workflows pin actions, fail missing live configuration, and disable the unreviewed mutation installer", () => {
  const workflowDirectory = new URL("../.github/workflows/", import.meta.url);
  const workflows = fs.readdirSync(workflowDirectory)
    .filter(name => name.endsWith(".yml"))
    .map(name => fs.readFileSync(new URL(name, workflowDirectory), "utf8"));
  for (const workflow of workflows) {
    for (const use of workflow.matchAll(/uses:\s+[^@\s]+@([^\s#]+)/g)) {
      assert.match(use[1], /^[0-9a-f]{40}$/);
    }
  }

  const live = fs.readFileSync(new URL("live-model-canary.yml", workflowDirectory), "utf8");
  assert.match(live, /OPENROUTER_API_KEY is required/);
  assert.match(
    live,
    /OPENROUTER_API_KEY: \$\{\{ secrets\.OPENROUTER_GITHUBPR_APIKEY \}\}/
  );
  assert.doesNotMatch(live, /OPENROUTER_GITHUBPR_APIKEY_NOFILTERING/);
  assert.doesNotMatch(live, /exit 0/);

  const noFilteringReferences = workflows
    .flatMap(workflow => workflow.match(/secrets\.OPENROUTER_GITHUBPR_APIKEY_NOFILTERING/g) ?? []);
  assert.equal(noFilteringReferences.length, 2);
  const testFlight = fs.readFileSync(new URL("testflight-feedback.yml", workflowDirectory), "utf8");
  assert.match(
    testFlight,
    /OPENROUTER_TESTFLIGHT_API_KEY: \$\{\{ secrets\.OPENROUTER_GITHUBPR_APIKEY_NOFILTERING \}\}/
  );

  const mutation = fs.readFileSync(new URL("mutation.yml", workflowDirectory), "utf8");
  assert.doesNotMatch(mutation, /^\s*brew\s+(?:tap|trust|install)/m);
  assert.doesNotMatch(mutation, /schedule:/);
  assert.match(mutation, /no reviewed, immutable runner artifact is pinned/);
});
