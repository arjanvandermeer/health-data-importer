import assert from "node:assert/strict";
import test from "node:test";
import { adaptMuterReport, mutationHTML } from "./adapt-muter-report.mjs";
import { evaluateMutations } from "./check-mutation-score.mjs";

const scope = ["Sources/HealthDataImporterCore/A.swift"];
function fixture(outcomes = ["failed", "passed", "runtimeError", "timeout", "buildError", "noCoverage"]) {
  return {
    globalMutationScore: 100, // Deliberately misleading upstream score.
    totalAppliedMutationOperators: outcomes.length,
    fileReports: [{ appliedOperators: outcomes.map((status, index) => ({
      testSuiteOutcome: status,
      mutationPoint: { filePath: `/temporary/project/${scope[0]}`,
        position: { line: index + 1, utf8Offset: index }, mutationOperatorId: "changeLogicalConnector" },
    })) }],
  };
}

test("Muter individual outcomes override its crash-inclusive aggregate score", () => {
  const report = adaptMuterReport(fixture(), scope);
  const result = evaluateMutations(report);
  assert.equal(result.score, 25);
  assert.deepEqual(result.counts, { Killed: 1, Survived: 1, Timeout: 1, NoCoverage: 1, CompileError: 1, InfrastructureCrash: 1 });
  assert.equal(result.failures.length, 2);
  assert.match(mutationHTML(report, result), /Score: 25.00%/);
  assert.match(mutationHTML(report, result), /InfrastructureCrash/);
});

test("adapter rejects partial, empty, duplicate, out-of-scope and unknown results", () => {
  for (const modify of [
    r => r.totalAppliedMutationOperators++,
    r => { r.fileReports = []; },
    r => { r.fileReports[0].appliedOperators = []; },
    r => { r.fileReports[0].appliedOperators[0].testSuiteOutcome = "newStatus"; },
    r => { r.fileReports[0].appliedOperators[0].mutationPoint.filePath = "Other.swift"; },
    r => { r.fileReports[0].appliedOperators[0].mutationPoint.position.line = 0; },
    r => { r.fileReports[0].appliedOperators[0].mutationPoint.position.utf8Offset = -1; },
    r => { r.fileReports[0].appliedOperators[0].mutationPoint.mutationOperatorId = ""; },
    r => { r.fileReports[0].appliedOperators.push(r.fileReports[0].appliedOperators[0]); r.totalAppliedMutationOperators++; },
  ]) {
    const raw = fixture(); modify(raw);
    assert.throws(() => adaptMuterReport(raw, scope));
  }
  assert.throws(() => adaptMuterReport(fixture([]), scope));
  assert.throws(() => adaptMuterReport(fixture(), [...scope, "Missing.swift"]));
  assert.throws(() => adaptMuterReport(null, scope));
});

test("HTML escapes mutation names instead of executing report content", () => {
  const raw = fixture(["passed"]);
  raw.fileReports[0].appliedOperators[0].mutationPoint.mutationOperatorId = '<script>"&';
  const report = adaptMuterReport(raw, scope);
  const html = mutationHTML(report, evaluateMutations(report));
  assert.doesNotMatch(html, /<script>/);
  assert.match(html, /&lt;script&gt;&quot;&amp;/);
});
