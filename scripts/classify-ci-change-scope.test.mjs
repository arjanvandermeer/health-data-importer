import assert from "node:assert/strict";
import test from "node:test";

import {
  changedFilesFromPayload,
  requiresAppleValidation,
} from "./classify-ci-change-scope.mjs";

test("paginated GitHub file responses retain exact filenames", () => {
  assert.deepEqual(changedFilesFromPayload([
    [{ filename: "Backend/index.mjs" }],
    [{ filename: "Sources/Core.swift" }],
  ]), ["Backend/index.mjs", "Sources/Core.swift"]);
});

test("backend, reviewer, and documentation-only changes stay on Linux", () => {
  assert.equal(requiresAppleValidation([
    "Backend/openrouter-worker/src/index.mjs",
    "Tools/openrouter-pr-review/test/review-policy.test.mjs",
    "README.md",
  ]), false);
});

test("Swift, test, package, and iOS changes require Apple validation", () => {
  for (const file of [
    "Sources/HealthDataImporterCore/Importer.swift",
    "Tests/HealthDataImporterTests/ImporterTests.swift",
    "Package.swift",
    "iOS/HealthDataImporterIOS/ImportHomeView.swift",
  ]) {
    assert.equal(requiresAppleValidation([file]), true, file);
  }
});

test("mixed changes require Apple validation", () => {
  assert.equal(requiresAppleValidation([
    "Backend/openrouter-worker/src/index.mjs",
    "Sources/HealthDataImporterCore/Importer.swift",
  ]), true);
});

test("empty, malformed, workflow, script, and unfamiliar paths fail closed", () => {
  assert.equal(requiresAppleValidation([]), true);
  assert.equal(requiresAppleValidation([null]), true);
  assert.equal(requiresAppleValidation([".github/workflows/ci.yml"]), true);
  assert.equal(requiresAppleValidation(["scripts/quality-gate.sh"]), true);
  assert.equal(requiresAppleValidation(["NewArea/file.txt"]), true);
});
